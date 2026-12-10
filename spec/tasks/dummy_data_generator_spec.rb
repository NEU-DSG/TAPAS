require 'rails_helper'
require 'support/shared_context/stub_solr.rb'
require 'support/shared_context/simple_project.rb'

RSpec::Matchers.define_negated_matcher :keep_unchanged, :change

RSpec.describe 'dummy_data_generator rake tasks' do
  include_context 'stub Solr'

  before(:all) do
    Rails.application.load_tasks
  end

  # The rake helper methods (record_image, check_queue_adapter, etc.) are defined
  # on the top-level main object at rake-load time.
  let(:rake_context) { TOPLEVEL_BINDING.eval('self') }
  let(:admin_email) { 'admin@example.com' }
  let(:debug_email) { 'debug@example.com' }
  let(:password) { 'password123!' }

  before(:each) do
    allow(rake_context).to receive(:record_image)
  end

  def stub_env(key, value)
    stub_const('ENV', ENV.to_h.merge(
      key => value.to_s
    ))
  end

  # This should be used in any example groups that create core files.
  def stub_tei_url
    # RAW_TEI_URL may be set in the test environment; override so attach_tei_file
    # uses the locally-generated XML instead of making a real HTTP request.
    stub_const('RAW_TEI_URL', nil)
  end

  def invoke(task_name)
    Rake::Task[task_name].reenable
    Rake::Task[task_name].invoke
  end

  # Set up an admin user. This is only used to test the `dummy_data_generator:admin_user` task and any
  # other task that calls it.
  def create_admin
    User.create!(name: "Admin't",
                 email: admin_email,
                 password: password,
                 admin_at: Time.current)
  end

  # Set up a debug non-admin user. This is only used to test the
  # `dummy_data_generator:debug_non_admin_user` task and any other task that calls it.
  def create_debug_user
    User.create!(name: "Debugn't",
                 email: debug_email,
                 password: password,
                 admin_at: Time.current)
  end

  # Create new non-admin users.
  def create_users_for_testing(total = 10)
    stub_env('num_non_admin_users', total)
    invoke('dummy_data_generator:non_admin_users')
  end

  # Invoke project creation and return the task's newly-created projects.
  def create_projects
    now = Time.current
    invoke('dummy_data_generator:projects')
    Project.where(created_at: now..Time.current)
  end

  # Invoke project member creation and return newly-created project members.
  def create_project_members
    now = Time.current
    invoke('dummy_data_generator:project_members')
    ProjectMember.where(created_at: now..Time.current)
  end

  # Invoke collection creation and return newly-created collections.
  def create_collections
    now = Time.current
    invoke('dummy_data_generator:collections')
    Collection.where(created_at: now..Time.current)
  end

  # Invoke core file creation and return newly-created core files.
  def create_core_files
    now = Time.current
    invoke('dummy_data_generator:core_files')
    CoreFile.where(created_at: now..Time.current)
  end

  shared_examples 'missing dependencies' do
    it 'raises a MissingDependencies error' do
      expect { subject }.to raise_error(MissingDependencies)
    end
  end

  shared_examples 'non-integer argument' do
    let(:env_key) { 'key' }

    # Set the given environment variable to ask for 'nope' when an integer is expected.
    before(:each) { stub_env(env_key, 'nope') }

    it 'raises an ArgumentError' do
      expect { subject }.to raise_error(ArgumentError)
    end
  end

  # ---------------------------------------------------------------------------
  # :admin_user
  # ---------------------------------------------------------------------------
  describe 'dummy_data_generator:admin_user' do
    subject(:rake_task) { invoke('dummy_data_generator:admin_user') }

    before(:each) do
      stub_const('ENV', ENV.to_h.merge(
        'DUMMY_ADMIN_EMAIL'    => admin_email,
        'DUMMY_ADMIN_PASSWORD' => password
      ))
    end

    it 'creates one admin user' do
      expect { rake_task }.to change { User.where.not(admin_at: nil).count }.by(1)
    end

    it 'sets name to Admin and stamps admin_at' do
      rake_task
      user = User.find_by(email: admin_email)
      expect(user.name).to eq('Admin')
      expect(user.admin_at).to be_present
    end

    context 'when an admin user already exists with the email set in ENV' do
      before(:each) { create_admin }

      it 'does not raise an error' do
        expect { rake_task }.not_to raise_error
      end

      it 'warns that a user with that email already exists' do
        expect { rake_task }.to output.to_stderr
      end

      it 'creates a new admin user with a different email address' do
        rake_task
        # Find the other user with `admin_at` that doesn't have the ENV email.
        num_other_admins = User.where.not(admin_at: nil).where.not(email: admin_email).count
        expect(num_other_admins).to eq(1)
      end
    end
  end

  # ---------------------------------------------------------------------------
  # :debug_non_admin_user
  # ---------------------------------------------------------------------------
  describe 'dummy_data_generator:debug_non_admin_user' do
    subject(:rake_task) { invoke('dummy_data_generator:debug_non_admin_user') }

    before do
      stub_const('ENV', ENV.to_h.merge(
        'DUMMY_DEBUG_EMAIL'    => debug_email,
        'DUMMY_DEBUG_PASSWORD' => password
      ))
    end

    it 'creates one debug user' do
      expect { rake_task }.to change(User, :count).by(1)
    end

    it 'sets name to Debug and leaves admin_at nil' do
      rake_task
      user = User.find_by(email: debug_email)
      expect(user.name).to eq('Debug')
      expect(user.admin_at).to be_nil
    end

    context 'when a user already exists with the email set in ENV' do
      before(:each) { create_debug_user }

      it 'does not raise an error' do
        expect { rake_task }.not_to raise_error
      end

      it 'warns that a user with that email already exists' do
        expect { rake_task }.to output.to_stderr
      end

      it 'does not create a new user' do
        expect { rake_task }.not_to change(User, :count)
      end
    end
  end

  # ---------------------------------------------------------------------------
  # :non_admin_users  (slow – creates 275 DB records)
  # ---------------------------------------------------------------------------
  describe 'dummy_data_generator:non_admin_users', :slow do
    subject(:rake_task) { invoke('dummy_data_generator:non_admin_users') }

    context 'by default, without environment variable `num_non_admin_users`' do
      it 'creates 275 users with no admin privileges' do
        expect { rake_task }.to change(User, :count).by(275)
        expect(User.where(admin_at: nil).count).to eq(275)
      end
    end

    context 'when the value of environment variable `num_non_admin_users` is not an integer' do
      # Set the environment variable to ask for 'nope' new users who aren't admins.
      include_examples 'non-integer argument' do
        let(:env_key) { 'num_non_admin_users' }
      end
    end

    context 'when environment variable `num_non_admin_users=100` is specified' do
      it 'creates 100 users with no admin privileges' do
        stub_env('num_non_admin_users', 100)
        expect { rake_task }.to change(User, :count).by(100)
        expect(User.where(admin_at: nil).count).to eq(100)
      end
    end
  end

  # ---------------------------------------------------------------------------
  # :projects
  # ---------------------------------------------------------------------------
  describe 'dummy_data_generator:projects' do
    # Explicitly set the subject of these specifications/tests as newly-created projects.
    subject(:new_projects) { create_projects }

    context 'when there are no non-admin users to become project depositors' do
      include_examples 'missing dependencies'
    end

    context 'when there are non-admin users to become project depositors' do
      before(:each) { create_users_for_testing }

      shared_examples 'common projects' do
        it 'creates the first 3 as private projects' do
          expect(new_projects.limit(3).where(is_public: false).count).to eq(3)
        end

        it 'creates at least 3 private projects' do
          expect(new_projects.where(is_public: false).count).to be >= 3
        end

        it 'reports the number of new private and public projects in standard output' do
          expect { new_projects }.to output(/\d+ private and \d+ public projects/).to_stdout
        end

        context 'when run a second time' do
          it 'does not raise errors' do
            expect { new_projects }.not_to raise_error
            expect { create_projects }.not_to raise_error
          end

          it 'does not affect previously-created projects' do
            prev_projects = create_projects.to_a
            # `keep_unchanged` is a negated matcher defined at the top of this file.
            expect { new_projects }.to keep_unchanged { prev_projects.pluck(:updated_at) }
          end
        end
      end # shared examples

      context 'by default, without environment variable `num_projects`' do
        it 'creates 45 projects' do
          expect { new_projects }.to change(Project, :count).by(45)
        end

        # We can't test for public projects in the other context, because there's a possibility all 5 will
        # be private.
        it 'creates at least 1 public project' do
          expect(new_projects.where(is_public: true).count).to be >= 1
        end

        # We can't test for record_image in the other context, because there's a possibility all 5 won't
        # have an image attached.
        it 'calls record_image for at least 1 project' do
          # In order to test this example, we need to invoke the Rake task AFTER stating what we expect of
          # `rake_context`.
          expect(rake_context).to receive(:record_image)
          create_projects
        end

        include_examples 'common projects'
      end

      context 'when the value of environment variable `num_projects` is not an integer' do
        # Set the environment variable to ask for 'nope' new projects.
        include_examples 'non-integer argument' do
          let(:env_key) { 'num_projects' }
        end
      end

      context 'when environment variable `num_projects=5` is specified' do
        # Set the environment variable to ask for 5 new projects.
        before(:each) do
          stub_env('num_projects', 5)
        end

        it 'creates 5 projects' do
          expect { new_projects }.to change(Project, :count).by(5)
        end

        include_examples 'common projects'
      end
    end
  end

  # ---------------------------------------------------------------------------
  # :project_members
  # ---------------------------------------------------------------------------
  describe 'dummy_data_generator:project_members' do
    # Explicitly set the subject of these specifications/tests.
    subject(:new_members) { create_project_members }

    # Create a hash where the key is a project ID and the value is the number of new project members.
    let(:members_per_project) { new_members.group(:project_id).count }

    context 'when no projects exist' do
      include_examples 'missing dependencies'
    end

    context 'when projects exist' do
      include_context 'simple project'

      context 'when no users exist' do
        before(:each) {
          # Delete the depositor now that the project is created, so there is 1 project and 0 users.
          depositor.destroy
        }
        include_examples 'missing dependencies'
      end

      shared_examples 'common project members' do
        it 'creates 0 to 17 new project members for every existing project' do
          # Only projects with 1+ new member will be represented in members_per_project...
          expect(members_per_project.values).to all ( be_between(1, 17).inclusive )
          # ...so we test all ProjectMembers too, remembering that with the depositor, there may be up 
          # to 18 total members.
          expect(ProjectMember.group(:project_id).count.values)
            .to all( be_between(1, 18).inclusive )
        end

        it 'creates 0 to 5 new owners per project' do
          expect(Project.all.to_a).to all(satisfy { |p| p.owner.size == 1 })
          new_members
          expect(Project.all.to_a).to all(satisfy { |p| p.owner.size > 0 && p.owner.size <= 6 })
        end

        it 'creates 0 to 12 new contributors per project' do
          expect(Project.all.to_a).to all(satisfy { |p| p.contributors.empty? })
          new_members
          expect(Project.all.to_a)
            .to all(satisfy { |p| p.contributors.empty? || p.contributors.size <= 12 })
        end
      end # shared examples

      context 'when 1 to 17 users exist' do
        it 'warns that there may not be enough users' do
          create_users_for_testing(2)
          expect { new_members }.to output.to_stderr
        end

        include_examples 'common project members'
      end

      context 'when at least 18 users exist' do
        before(:each) do
          # Create 17 users (the depositor makes 18).
          create_users_for_testing(17)
          # Create 5 more projects
          stub_env('num_projects', 5)
          @more_projects = create_projects
        end

        it 'does not issue a warning' do
          expect { new_members }.not_to output.to_stderr
        end

        include_examples 'common project members'

        it 'reports any new project members for every existing project' do
          project_ids = @more_projects.pluck(:id)
          project_ids.unshift(project.id)
          # The output pattern is "# project members in PROJECT_ID: PROJECT_TITLE:"
          expect { new_members }.to output {
              for pid in project_ids do
                match(/\d+ project members in #{pid}:/)
              end
            }.to_stdout
        end

        it 'creates new project members for most existing projects' do
          # We expect every project to be represented, but there is a low chance that no new project
          # members will be created for a project. We can expect 4 to 6 out of 6 projects will have new
          # members.
          expect(members_per_project.length)
            .to be_between(@more_projects.size - 1, @more_projects.size + 1).inclusive
        end
      end
    end
  end

  # ---------------------------------------------------------------------------
  # :collections
  # ---------------------------------------------------------------------------
  describe 'dummy_data_generator:collections' do
    # Explicitly set the subject of these specifications/tests.
    subject(:new_collections) { create_collections }

    context 'when no projects exist' do
      it 'raises a MissingDependencies error' do
        expect { new_collections }.to raise_error(MissingDependencies)
      end
    end

    context 'when a project exists but without users' do
      include_context 'simple project'

      context 'when there are no TAPAS users at all' do
        before(:each) {
          # Delete the project depositor, so there is 1 project and 0 users.
          depositor.destroy
        }
        include_examples 'missing dependencies'
      end

      context 'when there are users but a project has no owners' do
        before(:each) {
          # Create a few more users so the `User.all.empty?` test passes.
          create_users_for_testing(2)
          # Delete the project depositor, so there is 1 project and 0 owners.
          depositor.destroy
        }
        include_examples 'missing dependencies'
      end
    end

    shared_examples 'common collections' do
      it 'creates 0 to 10 collections per project' do
        expect(Project.pluck(:id))
          .to all(satisfy { |pid| 
            expect(new_collections.where(project_id: pid).count)
              .to be_between(0, 10).inclusive
          })
      end

      it 'chooses a project owner as a depositor' do
        for pid in Project.pluck(:id) do
          owners = ProjectMember.where(project_id: pid)
                                .where(role: 'owner').pluck(:user_id)
          new_collections.where(project_id: pid).each do |collection|
            expect(owners).to include(collection.depositor_id)
          end
        end
      end

      it 'reports the total number of collections added to a project' do
        expect { new_collections }
          .to output(/Created \d+ collections in (public|private) project \d+/).to_stdout
      end

      it 'reports the number of public and private collections added to a project' do
        expect { new_collections }.to output {
          match(/\d+ private collections/).and
          match(/\d+ public collections/)
        }.to_stdout
      end
    end # shared examples

    context 'when a project with owners exists' do
      include_context 'simple project with contributor'

      context 'and the project is public' do
        include_context 'simple project with contributor'
        include_examples 'common collections'

        it 'creates a mix of public and private collections' do
          num_new = new_collections.count
          public_collections = new_collections.where(is_public: true).count
          private_collections = new_collections.where(is_public: false).count
          expect(public_collections).to be_between(0, num_new).inclusive
          expect(private_collections).to be_between(0, num_new).inclusive
        end
      end

      context 'and the project is private' do
        # Modify the shared context to make the simple project private.
        include_context 'simple project with contributor' do
          let!(:is_project_public) { false }
        end

        include_examples 'common collections'

        it 'creates no public collections' do
          expect(new_collections.where(is_public: true)).to be_empty
        end
      end

      context 'and the task is run twice' do
        include_context 'simple project with contributor'
        before(:each) {
          # Create an initial batch of collections for the project. If the first call doesn't produce 
          # any collections, try again.
          coll_pass = []
          while coll_pass.empty? do
            coll_pass = create_collections
          end
          coll_pass
        }

        it 'does not issue a warning' do
          expect { new_collections }.not_to output.to_stderr
        end

        include_examples 'common collections'
      end
    end

    context 'when many projects exist' do
      include_context 'simple project with contributor'

      before(:each) {
        # Create 16 users (in addition to the 2 from the shared context).
        create_users_for_testing(16)
        # Create 5 more projects.
        stub_env('num_projects', 5)
        @more_projects = create_projects
      }

      include_examples 'common collections'

      it 'reports new collections for every existing project' do
        project_ids = @more_projects.pluck(:id)
        project_ids.unshift(project.id)
        expect { new_collections }.to output {
          project_ids.each do |pid|
            match(/Created \d+ collections in (public|private) project #{pid}:/)
          end
        }.to_stdout
      end
    end
  end

  # ---------------------------------------------------------------------------
  # :core_files
  # ---------------------------------------------------------------------------
  describe 'dummy_data_generator:core_files' do
    # Explicitly set the subject of these specifications/tests.
    subject(:new_core_files) {
      cf_pass = []
      # Make sure there are SOME created core files.
      while cf_pass.empty? do
        cf_pass = create_core_files
      end
      cf_pass
    }

    before(:each) { stub_tei_url }

    # Given an enumerable of core files, create a hash where a project is the key, and the value is an
    # array of the project's core files.
    def core_files_by_project(core_files)
      # If there is no project with a given key (e.g. if a project had no core files created), the hash
      # returns an empty array.
      projects = Hash.new(Array.new)
      core_files.each { |cf|
        p = cf.project
        if projects.has_key?(p)
          projects[p].append(cf)
        else
          projects[p] = [ cf ]
        end
      }
      projects
    end

    context 'when no projects exist' do
      include_examples 'missing dependencies'
    end

    context 'when no collections exist' do
      include_context 'simple project'
      include_examples 'missing dependencies'
    end

    context 'when no users exist' do
      include_context 'simple project with contributor and collection'
      before(:each) {
        # Destroy the existing users. The tests for collections and projects will pass, but without any
        # users, MissingDependencies will be triggered.
        depositor.destroy
        second_user.destroy
      }

      include_examples 'missing dependencies'
    end

    shared_examples 'common core files' do
      it 'creates core files per project, between 0 and 5 times the number of that project’s collections' do
        cf_by_project = core_files_by_project(new_core_files)
        Project.all.each { |p|
          expect(cf_by_project[p.id].length).to be_between(0, 5 * p.collections.length).inclusive
        }
      end

      it 'reports the number of core files to be created in each affected project' do
        expect { new_core_files }.to output {
          core_files_by_project(new_core_files).each_pair { |pid, core_files|
            match(/Creating #{core_files.size} core files in \d+ collections in project #{pid}/)
          }
        }.to_stdout
      end

      it 'chooses any project member as a depositor' do
        core_files_by_project(new_core_files).each_pair { |p, core_files|
          members = ProjectMember.where(project_id: p.id).pluck(:user_id)
          core_files.each { |cf|
            expect(members).to include(cf.depositor_id)
          }
        }
      end

      it 'associates each core file with 1 or more collections in a project' do
        new_core_files.each do |cf|
          expect(cf.collections.count).to be >= 1
        end
      end

      it 'attaches a TEI file to each core file' do
        new_core_files.each do |cf|
          expect(cf.tei_file).to be_attached
        end
      end

      it 'assigns a valid ography type to each ography file' do
        new_core_files.where.not(ography_type: nil).each do |cf|
          expect(CoreFile.all_ography_types).to include(cf.ography_type)
        end
      end

      it 'reports on the number of collections associated with each core file' do
        expect { new_core_files }.to output {
          new_core_files.each do |cf|
            matches(/Core file #{cf.id} is associated with \d+ collections/)
          end
        }.to_stdout
      end

      # Tests for projects that have had core files created. Note that this context doesn't actually
      # have any special setup, but the context description is useful for distinguishing that projects
      # only get these reports when new core files exist.
      context 'when core files have been created for a given project' do
        it 'reports new core files for every existing collection in that project' do
          expect { new_core_files }.to output {
            core_files_by_project(new_core_files).each_pair { |p, cf|
              # Check each project that had new core files generated: Is each of its collections 
              # reported on in standard output?
              p.collections.each { |c|
                matches(/Collection #{c.id} now has \d+ core files/)
              }
            }
          }.to_stdout
        end

        it 'reports on the total number of new core files' do
          expect { new_core_files }.to output(/Created \d+ total core files:/).to_stdout
        end

        it 'reports on the number of new private and new public core files' do
          expect { new_core_files }.to output(/\d+ private, \d+ public/).to_stdout
        end

        it 'reports on the number of new regular TEI and new ’ography core files' do
          expect { new_core_files }.to output(/\d+ regular, \d+ 'ographies/).to_stdout
        end
      end
    end # shared examples

    context 'when a collection with project members exists' do
      context 'and the collection is public' do
        include_context 'simple project with contributor and collection'

        it 'creates a random number of public and private core files' do
          # There should be at least 1 core file.
          expect(new_core_files.count).to be >= 1
          # There can be 0 or more core files that are public/private.
          expect(new_core_files.where(is_public: true).count).to be >= 0
          expect(new_core_files.where(is_public: false).count).to be >= 0
        end

        include_examples 'common core files'
      end

      context 'and the collection is private' do
        # Modify the shared context to make the simple project and collection private.
        include_context 'simple project with contributor and collection' do
          let!(:is_project_public) { false }
        end

        it 'creates no public core files' do
          expect(new_core_files.where(is_public: true)).to be_empty
          # In this context a core file will be created, so the count will be at least 1.
          expect(new_core_files.where(is_public: false).count).to be >= 1
        end

        include_examples 'common core files'
      end
    end

    context 'when run twice' do
      include_context 'simple project with contributor and collection'
      before(:each) { create_core_files }

      it 'does not raise an error' do
        expect { new_core_files }.not_to raise_error
      end

      include_examples 'common core files'
    end

    context 'when many projects and collections exist', :slow do
      before(:each) {
        create_users_for_testing(18)
        stub_env('num_projects', 6)
        create_projects
        create_project_members
        create_collections
      }

      include_examples 'common core files'

      it 'reports the number of core files to be created for every existing project' do
        project_ids = Project.pluck(:id)
        expect { new_core_files }.to output {
          project_ids.each do |pid|
            matches(/Creating \d+ core files in \d+ collections in project #{pid}$/)
          end
        }.to_stdout
      end
    end
  end

  # ---------------------------------------------------------------------------
  # :user_records
  # ---------------------------------------------------------------------------
  describe 'dummy_data_generator:user_records' do
    # Explicitly set the subject of these specifications/tests.
    subject(:rake_task) { invoke('dummy_data_generator:user_records') }

    before(:each) do
      stub_const('ENV', ENV.to_h.merge(
        'DUMMY_ADMIN_EMAIL'    => admin_email,
        'DUMMY_ADMIN_PASSWORD' => password,
        'DUMMY_DEBUG_EMAIL'    => debug_email,
        'DUMMY_DEBUG_PASSWORD' => password
      ))
    end

    it 'does not raise an error' do
      expect { rake_task }.not_to raise_error
    end

    context 'when admin and debug users already exist matching the ENV properties' do
      before(:each) {
        create_admin
        create_debug_user
      }

      it 'does not raise an error' do
        expect { rake_task }.not_to raise_error
      end
    end
  end

  # ---------------------------------------------------------------------------
  # :non_user_records
  # ---------------------------------------------------------------------------
  describe 'dummy_data_generator:non_user_records', :slow do
    # Explicitly set the subject of these specifications/tests.
    subject(:rake_task) { invoke('dummy_data_generator:non_user_records') }

    before(:each) { stub_tei_url }

    context 'when there are no users' do
      include_examples 'missing dependencies'
    end

    context 'when users have already been created' do
      before(:each) { create_users_for_testing(20) }

      it 'creates new projects, project members, collections, and core files' do
        expect { rake_task }.to change { Project.all.count }.by(45) &
                                change { ProjectMember.all.count } &
                                change { Collection.all.count } &
                                change { CoreFile.all.count }
      end

      context 'when environment variable `num_projects=5` is specified' do
        before(:each) {
          stub_env('num_projects', '5')
        }

        it 'creates 5 new projects, and project members, collections, and core files for those projects' do
          expect { rake_task }.to change { Project.all.count }.by(5) &
                                  change { ProjectMember.all.count } &
                                  change { Collection.all.count } &
                                  change { CoreFile.all.count }
        end
      end

      context 'when projects, project members, collections, and/or core files already exist' do
        before(:each) {
          stub_env('num_projects', 6)
          # When saving each batch of objects, convert to an Array. Relations will change to include
          # the newly-created objects.
          @prev_projects = create_projects.to_a
          @prev_members = create_project_members.to_a
          @prev_collections = create_collections.to_a
          @prev_core_files = create_core_files.to_a
          @after_setup_tasks = Time.current
        }

        it 'does not raise an error' do
          expect { rake_task }.not_to raise_error
        end

        it 'creates new projects' do
          # This task invocation will also be affected by `num_projects=6` in ENV.
          expect { rake_task }.to change { Project.all.count }.by(6)
          # We expect the number of previous projects to (still) be 6.
          expect(@prev_projects.size).to eq(6)
        end

        it 'creates new project members, collections, and core files for its new projects' do
          rake_task
          prev_project_ids = @prev_projects.pluck(:id)
          new_members = ProjectMember.where(created_at: @after_setup_tasks..)
          new_collections = Collection.where(created_at: @after_setup_tasks..)
          new_core_files = CoreFile.where(created_at: @after_setup_tasks..)

          # Check that there are new ProjectMembers, and they weren't created for older projects.
          expect(new_members.count).to be > 0
          expect(prev_project_ids).not_to include(new_members.pluck(:project_id))

          # Check that there are new Collections, and they weren't created for older projects.
          expect(new_collections.count).to be > 0
          new_collections.each { |coll|
            expect(prev_project_ids).not_to include(coll.project.id)
          }

          # Check that there are new Core Files, and they weren't created for older collections.
          expect(new_core_files.count).to be > 0
          new_core_files.each { |cf|
            expect(@prev_collections.pluck(:id)).not_to include(cf.collections.pluck(:id))
          }
        end

        it 'does not change existing projects, project members, collections, or core files' do
          # `keep_unchanged` is a negated matcher defined at the top of this file.
          expect { rake_task }.to keep_unchanged { @prev_projects.pluck(:updated_at) } &
                                  keep_unchanged { @prev_members.pluck(:updated_at) } &
                                  keep_unchanged { @prev_collections.pluck(:updated_at) } &
                                  keep_unchanged { @prev_core_files.pluck(:updated_at) }
        end
      end
    end
  end

  # ---------------------------------------------------------------------------
  # :run_all
  # ---------------------------------------------------------------------------
  describe 'dummy_data_generator:run_all', :slow do
    # Explicitly set the subject of these specifications/tests.
    subject(:rake_task) { invoke('dummy_data_generator:run_all') }

    before(:each) do
      stub_tei_url
      stub_const('ENV', ENV.to_h.merge(
        'DUMMY_ADMIN_EMAIL'    => admin_email,
        'DUMMY_ADMIN_PASSWORD' => password
      ))
    end

    it 'does not raise an error' do
      expect { rake_task }.not_to raise_error
    end

    context 'when the database is already populated' do
      include_context 'simple project with contributor and collection'

      before(:each) {
        create_admin
        create_debug_user
        # Make sure SOME core files are created before invoking the full task.
        cf = []
        while cf.empty? do
          cf = create_core_files
        end
      }

      it 'does not raise an error' do
        expect { rake_task }.not_to raise_error
      end
    end
  end

  # ---------------------------------------------------------------------------
  # :delete_indexed
  # ---------------------------------------------------------------------------
  describe 'dummy_data_generator:delete_indexed' do
    it 'delegates to SolrHelpers.delete_all_indexed_records' do
      expect(SolrHelpers).to receive(:delete_all_indexed_records)
      invoke('dummy_data_generator:delete_indexed')
    end
  end
end
