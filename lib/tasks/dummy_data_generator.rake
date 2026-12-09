namespace :dummy_data_generator do
  require "faker"
  require "net/http"
  require "open-uri"

  # Custom error to use when a task can't be run in isolation.
  class MissingDependencies < StandardError; end

  IMAGE_BASE_URL = ENV.fetch("IMAGE_BASE_URL", nil)
  RAW_TEI_URL = ENV.fetch("RAW_TEI_URL", nil)

  # Very low chance for something to be intentionally empty.
  def do_make_empty?
    Random.rand(101) >= 95
  end

  # Pick a number between 0 and 3. If the number is 3, add an image.
  def is_one_in_four?
    Random.rand(4) == 3
  end

  # Tally the number of private and public items in an array of keywords.
  def tally_public_and_private(visibilities = Array.new)
    # First, remove any values that are *not* the keywords we want to tally. Then, tally.
    tallied = visibilities.select { |p| p == "public" or p == "private" }.tally

    # Make sure there is a count for both "public" and "private", even if that count is zero.
    ["public", "private"].each do |key|
      if !tallied.has_key?(key)
        tallied.store(key, 0)
      end
    end

    tallied
  end


  # Helper method to check queue adapter configuration
  desc "checks queue adapter configuration"
  task check_queue_adapter: :environment do
    adapter = ActiveJob::Base.queue_adapter
    adapter_name = adapter.class.name

    puts "\n" + "=" * 80
    puts "Queue Adapter Check"
    puts "=" * 80

    case adapter_name
    when "ActiveJob::QueueAdapters::AsyncAdapter"
      puts "✓ Using AsyncAdapter (Development)"
      puts "  - Jobs process asynchronously in background threads"
      puts "  - No external workers required"
      puts "  - ActiveStorage file processing will happen automatically"
    when "ActiveJob::QueueAdapters::SolidQueueAdapter"
      puts "✓ Using Solid Queue (Production)"
      puts "  - Database-backed persistent job queue"
      puts "  - Make sure workers are running: bin/rails solid_queue:start"
      puts ""
      print "Are Solid Queue workers running? (y/N): "
      response = STDIN.gets.chomp.downcase
      unless response == "y" || response == "yes"
        puts "\nWarning: File processing may be delayed without workers."
        puts "Start workers with: bin/rails solid_queue:start"
        print "Continue anyway? (y/N): "
        continue = STDIN.gets.chomp.downcase
        unless continue == "y" || continue == "yes"
          puts "Aborted. Please start Solid Queue workers and try again."
          exit 1
        end
      end
    else
      puts "⚠ Using #{adapter_name}"
      puts "  - Custom queue adapter detected"
      puts "  - Ensure your workers are properly configured"
    end

    puts "=" * 80 + "\n"
  end

  def record_image(record, image_name = nil)
    url = "#{IMAGE_BASE_URL}"
    image_data = URI.open(url)
    image_name ||= "#{record.class}_#{record.__id__}"
    depositor_id = record.is_a?(User) ? record.id : record.depositor_id

    record_assoc_image_file = ImageFile.create!(
      title: image_name,
      depositor_id: depositor_id,
      imageable_type: record.class.name,
      imageable_id: record.id,
      file_format: image_data.content_type,
      image_url: url
    )

    # Attach the file to the ImageFile model (not directly to the record)
    record_assoc_image_file.file.attach(io: image_data, filename: record_assoc_image_file.title, content_type: record_assoc_image_file.file_format)
    record_assoc_image_file.save

    puts "Image file attached for #{record.class} #{record.id}"
  end

  # Create a given number of new projects.
  # If `num_projects` is not defined in ENV, 45 projects are created.
  def create_projects
    if User.all.where(admin_at: nil).empty?
      raise MissingDependencies, 
        'Cannot create projects without non-admin users to use as depositors'
    end
    # Check the number of Projects we had before creating new ones.
    older_projects = Project.count
    # If the Rake task is called with an argument for "num_projects", use that value as the number of
    # projects to create. Integer() will throw an ArgumentError if the value can't be converted.
    num_projects = !ENV['num_projects'].nil? ? Integer(ENV['num_projects']) : 45
    # Keep track of new projects and their public and private status.
    new_project_ids = Array.new
    availability = Array.new

    num_projects.times do |i|
      # The first three projects are private. Otherwise, pick a number between 0 and 
      # 2. If the number is 2, the project is private.
      is_private = i < 3 ? true : Random.rand(3) == 2
      # Generate an institution string for some projects.
      institution = is_one_in_four? ? Faker::University.name : nil

      new_project = Project.create!(title: Faker::Company.bs,
                                    description: Faker::Lorem.paragraph,
                                    depositor_id: User.all.where(admin_at: nil).sample.id,
                                    is_public: !is_private,
                                    institution: institution
      )

      # Attach an image to some projects.
      if is_one_in_four?
        record_image(new_project)
      end

      new_project_ids.push(new_project.id)
      availability.push(is_private ? 'private' : 'public')
    end

    # Report on the visibility of the created projects.
    tallies = tally_public_and_private(availability)
    puts "Created #{ tallies['private'] } private and #{ tallies['public'] } public projects."

    # If the number of projects isn't what we expected, give a warning.
    if Project.count != num_projects + older_projects
      num_new = Project.count - older_projects
      warn "WARNING: #{num_new} projects created, expected #{num_projects + older_projects}"
    end

    # Output the new project IDs, so they can be used in other tasks.
    new_project_ids
  end

  # Create project members for a given array of project ids.
  # If no array is provided, all projects have members added.
  def create_project_members(project_ids = Project.all.ids)
    projects = Project.find(project_ids)

    # Make sure there are projects to create members for.
    if Project.all.empty?
      raise MissingDependencies, 'Cannot create project members without projects'
    elsif projects.empty?
      warn 'WARNING: Found no projects for the given IDs. No project members will be created.'
      return nil
    end

    # Make sure there are at least 18 non-admin users to serve as project members.
    if User.all.empty?
      # This conditional should never be met: a project can only be created with a depositor user.
      raise MissingDependencies, 'Cannot create project members without users'
    elsif User.where(admin_at: nil).count < 18
      warn "WARNING: There may not be enough users available to fully populate projects."
      warn "  Did you run the dummy_data_generator:non_admin_users task?"
    end

    projects.each do |project|
      # Populate a project's members from non-admins.
      available_users = User.all.select { |u| u.admin_at.nil? }.map(&:id)
      # The depositor should have already been added, so remove them from the pool.
      available_users.delete(project.depositor_id)
      num_contributors = Random.rand(13)   # 0 to 12
      num_owners = Random.rand(6)   # 0 to 5, plus the depositor

      if available_users.count < num_owners + num_contributors
        warn "WARNING: There aren't enough users available to fully populate project #{project.id}."
      end

      # Project owner
      # - Has full edit access for the project
      # - Can create collections and core files
      # Create any additional owners (besides the depositor).
      num_owners_added = 0
      num_owners.times do
        user_id = available_users.sample
        if !user_id.nil?
          available_users.delete(user_id)
  
          ProjectMember.create!(project_id: project.id,
                                user_id: user_id,
                                role: "owner"
          )
          num_owners_added += 1
        end
      end

      # Project contributor
      # - Has access to a TAPAS project but is not an owner
      # - Can create core files but not collections
      num_contributors_added = 0
      num_contributors.times do
        user_id = available_users.sample
        if !user_id.nil?
          available_users.delete(user_id)
  
          ProjectMember.create!(project_id: project.id,
                                user_id: user_id,
                                role: "contributor"
          )
          num_contributors_added += 1
        end
      end

      puts "#{ProjectMember.where(project_id: project.id).count} project members in #{project.id}: #{project.title}:"
      puts "    #{num_owners_added} project owners created (+ depositor)"
      puts "    #{num_contributors_added} contributors created"
    end
  end

  # Create collections for a given array of project ids.
  # If no array is provided, all projects have collections added.
  def create_collections(project_ids = Project.all.ids)
    # Keep track of new collections.
    new_collection_ids = Array.new
    projects = Project.find(project_ids)

    # Make sure there are projects to create collections for.
    if Project.all.empty?
      raise MissingDependencies, 'Cannot create collections without projects'
    elsif projects.empty?
      warn 'WARNING: Found no projects for the given IDs. No collections will be created.'
      return new_collection_ids
    end

    # Make sure there are users who can be collection depositors.
    if User.all.empty?
      # This conditional should never be met: a project can only be created with a depositor user.
      raise MissingDependencies, 'Cannot create collections without users'
    end

    projects.each do |project|
      project_owners = ProjectMember.where(project_id: project.id).where(role: 'owner').shuffle
      # Choose a project owner as a depositor.
      depositor = project_owners.sample&.user_id
      num_collections = do_make_empty? ? 0 : 1 + Random.rand(10) # 0 to 10
      # Keep track of the number of new collections and whether they're publicly visible.
      new_collections = 0
      availability = Array.new

      if project_owners.empty?
        # This conditional should never be met: a project can only be created with a depositor user, a 
        # project owner.
        raise MissingDependencies, 'Cannot create collections without a project owner'
      end

      num_collections.times do
        # If the project is public, the collection can be public or private.
        # If the project is private, the new collection must be too.
        visibility = project.is_public ? [true, false].sample : false

        collection = Collection.create!(title: Faker::Food.dish,
                                        description: Faker::GreekPhilosophers.quote,
                                        depositor_id: depositor,
                                        project_id: project.id,
                                        is_public: visibility
        )

        if !collection.nil?
          new_collection_ids.push(collection.id)
          availability.push(visibility ? 'public' : 'private')
          new_collections += 1
        end

        if is_one_in_four?
          record_image(collection)
        end
      end

      if num_collections != new_collections
        warn "WARNING: Expected #{num_collections} new collections for project #{project.id}, got #{new_collections}:"
      else
        puts "Created #{num_collections} collections in #{ project.is_public ? 'public' : 'private' } project #{project.id}:"
      end

      # Report on the visibility of the created collections.
      tallies = tally_public_and_private(availability)
      puts "    #{ tallies['private'] } private collections"
      puts "    #{ tallies['public'] } public collections"
    end

    # Now that we've created all the collections, output their IDs for possible core file creation.
    new_collection_ids
  end

  def create_core_files(collection_ids = Collection.pluck(:id))
    modifiable_collections = Array.new
    if !collection_ids.nil?
      modifiable_collections = Collection.find(collection_ids)
    end

    if Project.all.empty?
      raise MissingDependencies, 'Cannot create core files without projects'
    elsif Collection.all.empty?
      raise MissingDependencies, 'Cannot create core files without collections'
    elsif modifiable_collections.empty?
      warn 'WARNING: Found no collections for the given IDs. No core files will be created.'
      return Array.new
    elsif User.all.empty?
      raise MissingDependencies, 'Cannot create core files without users'
    end

    ography_types = CoreFile.all_ography_types

    modifiable_collections.group_by { |c| c.project_id }
               .each_pair do |project_id, project_collections|
      project = Project.find(project_id)
      # Any project member can create a core file.
      project_members = ProjectMember.where(project_id: project_id).shuffle
      # Track the created core files and 'ographies, and public or private status.
      new_core_files = 0
      new_ographies = 0
      availability = Array.new
      available_collections = Array.new

      # Sometimes collections can be empty. Take those out of the pool for core file attachment.
      project_collections.each do |c|
        if !do_make_empty?
          available_collections.push(c)
        end
      end
      num_usable_collections = available_collections.length

      # Choose an upper bound on the number of core files per project by multiplying the number of
      # collections by 5.
      num_core_files = do_make_empty? 
                      || num_usable_collections == 0 ? 0
                                                     : Random.rand(5 * num_usable_collections)
      puts "Creating #{num_core_files} core files in #{num_usable_collections} collections in project #{project_id}"

      # Create regular TEI content files
      num_core_files.times do |i|
        # This core file will be associated with between 1 and `num_usable_collections`.
        my_collections = available_collections.sample(1 + Random.rand(num_usable_collections))
        depositor = project_members.sample&.user_id
        # If all collections are public, the core file can be public or private.
        # If any collection is private, the core file must be too.
        is_public = my_collections.all? { |c| c.is_public } ? [ true, false ].sample : false
        # Choose a number between 0 and 3. If it's 3, make this core file an 'ography.
        is_ography = is_one_in_four?

        core_file = CoreFile.create!( title: "#{Faker::Book.title} #{i + 1}",
                                      description: Faker::Book.genre,
                                      depositor_id: depositor,
                                      collections: my_collections.compact,
                                      is_public: is_public,
                                      ography_type: is_ography ? ography_types.sample : nil,
                                      tei_authors: Faker::Creature.name
        )
        availability.push(is_public ? 'public' : 'private')
        new_core_files += 1
        if is_ography
          new_ographies += 1
        end

        # Attach TEI file (required for non-ography files)
        attach_tei_file(core_file)

        puts "  Core file #{core_file.id} is associated with #{core_file.collections.length} collections"
        if !core_file.save
          warn "Create Core Files task failed: #{core_file.errors.full_messages.join(', ')}"
        end
      end

      # Clear connection pool after each project
      ActiveRecord::Base.connection_pool.release_connection

      # Only report on a project's stats if a core file has been added.
      if num_core_files != 0
        # Report on the modifiable collections of this project (even ones with no core files).
        project_collections.each do |collection|
          puts "  Collection #{ collection.id } now has #{ collection.core_files.length } core files"
        end
  
        tallies = tally_public_and_private(availability)
        puts "  Created #{new_core_files} total core files:"
        puts "    #{ tallies['private'] } private, #{ tallies['public'] } public"
        puts "    #{new_core_files - new_ographies} regular, #{new_ographies} 'ographies"
      end
    end

    puts "Core file creation complete!"
  end

  def attach_tei_file(core_file)
    # Create a minimal valid TEI XML document
    tei_content = <<~XML
      <?xml version="1.0" encoding="UTF-8"?>
      <TEI xmlns="http://www.tei-c.org/ns/1.0">
        <teiHeader>
          <fileDesc>
            <titleStmt>
              <title>#{core_file.title}</title>
            </titleStmt>
            <publicationStmt>
              <p>Sample TEI document for #{core_file.title}</p>
            </publicationStmt>
            <sourceDesc>
              <p>Generated dummy data</p>
            </sourceDesc>
          </fileDesc>
        </teiHeader>
        <text>
          <body>
            <p>This is a sample TEI document.</p>
          </body>
        </text>
      </TEI>
    XML

    # If RAW_TEI_URL is provided, try to fetch real TEI content
    if RAW_TEI_URL.present?
      begin
        tei_data = URI.open(RAW_TEI_URL)
        core_file.tei_file.attach(io: tei_data, filename: "#{core_file.title.parameterize}.xml", content_type: "application/xml")
        return
      rescue => e
        puts "Failed to fetch TEI from URL, using generated content: #{e.message}"
      end
    end

    # Use generated TEI content as fallback
    core_file.tei_file.attach(
      io: StringIO.new(tei_content),
      filename: "#{core_file.title.parameterize}.xml",
      content_type: "application/xml"
    )
  end

  desc "generate all dummy data"
  task run_all: [:environment, :check_queue_adapter] do
    # Start or restart Solr service for connection to instance
    system("solr restart")

    Rake::Task["dummy_data_generator:user_records"].invoke
    Rake::Task["dummy_data_generator:non_user_records"].invoke
  end

  desc "create user table records"
  task user_records: :environment do
    puts "Creating admin user..."
    Rake::Task["dummy_data_generator:admin_user"].invoke

    puts "Creating debug user..."
    Rake::Task["dummy_data_generator:debug_non_admin_user"].invoke

    Rake::Task["dummy_data_generator:non_admin_users"].invoke
  end

  desc "create non-user table records"
  task non_user_records: [:environment, :check_queue_adapter] do
    puts "Creating projects..."
    new_projects = create_projects

    puts "Creating project members..."
    create_project_members(new_projects)

    puts "Creating collections..."
    new_collections = create_collections(new_projects)

    puts "Creating core files"
    create_core_files(new_collections)
  end

  desc "creates projects"
  task projects: :environment do
    create_projects
  end

  desc "creates project members"
  task project_members: :environment do
    create_project_members
  end

  desc "creates collections"
  task collections: :environment do
    create_collections
  end

  desc "creates core files"
  task core_files: [:environment, :check_queue_adapter] do
    create_core_files
  end

  desc "creates admin user"
  task admin_user: :environment do
    email = ENV.fetch("DUMMY_ADMIN_EMAIL")
    password = ENV.fetch("DUMMY_ADMIN_PASSWORD")

    # Check for an existing user with the dummy admin email address. Users must have unique emails.
    if User.where(email: email).exists?
      warn "Found existing user for #{email}"
      puts "Creating admin with fake credentials instead."
      email = Faker::Internet.email
      password = Faker::Internet.password
    end

    user = User.create!(name: "Admin",
                        email: email,
                        password: password,
                        admin_at: Time.current
    )

    if user.nil?
      warn "Could not create an admin user for email address #{email}"
    else
      puts "Admin user #{user.id} has been created."
    end
  end

  desc "creates debug non-admin user"
  task debug_non_admin_user: :environment do
    email = ENV.fetch("DUMMY_DEBUG_EMAIL")
    password = ENV.fetch("DUMMY_DEBUG_PASSWORD")

    if User.where(email: email).exists?
      warn "Found existing debug user with email #{email}; skipping"
    else
      user = User.create!(name: "Debug",
                          email: email,
                          bio: Faker::Lorem.paragraph,
                          password: password
      )

      if user.nil?
        warn "Could not create an admin user for email address #{email}"
      else
        puts "Debug non-admin user #{user.id} has been created."
      end
    end
  end

  desc "creates non-admin users"
  task non_admin_users: :environment do
    # Create 275 new non-admin users if "num_non_admin_users" was not set.
    num_non_admin_users = ENV['num_non_admin_users'].nil? ? 275 : Integer(ENV['num_non_admin_users'])
    puts "Creating #{num_non_admin_users} non-admin users..."
    
    new_users = 0
    num_non_admin_users.times do
      user = User.create!(name: Faker::Name.unique.name,
                          email: Faker::Internet.email,
                          bio: Faker::Lorem.paragraph,
                          password: Faker::Internet.password
      )

      if !user.nil?
        new_users += 1
      end
    end
    
    if new_users != num_non_admin_users
      warn "WARNING: Expected #{num_non_admin_users} new users, got #{new_users}."
    else
      puts "Created #{new_users} non-admin users."
    end
  end

  desc "deletes records from solr index"
  task delete_indexed: :environment do
    SolrHelpers.delete_all_indexed_records
  end
end
