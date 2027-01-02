*   Skip Kamal in `rails new --skip-dev-gems`.

    The option used to leave out only `web-console`. It now implies
    `--skip-kamal`, as `kamal` is a development gem of new applications.

    *Rafael Mendonça França*

*   Use `image_processing` 2 in the `Gemfile` of new applications.

    `image_processing` 1.x has two critical security advisories without a fixed
    1.x release, so a new application failed its own `bin/bundler-audit`.

    `image_processing` 2 no longer depends on `ruby-vips` or `mini_magick`. New
    applications list `ruby-vips`; add `gem "mini_magick", "~> 5.1"` to use the
    `:mini_magick` variant processor. The same applies to existing applications
    that upgrade to `image_processing` 2.

    *Viktor Schmidt*

*   Put the `kamal` gem in the `development` group of the `Gemfile` of new applications.

    Kamal is deploy tooling, so it doesn't need to be in the production bundle. Since
    Kamal 2.13 allows `net-ssh` 8, which depends on the `openssl` gem, building the
    generated `Dockerfile` failed because the build stage has no OpenSSL headers.

    *Jay Kava*

*   Run the tests in directories and globs passed to `bin/rails test` along with a test line.

    `bin/rails test test/models/post_test.rb:5 test/controllers` loaded the tests in
    `test/controllers` but didn't run them.

    *Andy Wang*

*   Fix `bin/rails test FILE:LINE` failing when the suite includes tests defined by `eval` or tests without a Ruby source location.

    *Andy Wang*

*   Skip Solid installers whose gem is not in the `Gemfile` of a new application.

    A template that removed `solid_cache` from the `Gemfile` made `rails new`
    abort with `Unrecognized command "solid_cache:install"`, because the
    generator ran every Solid installer. It now runs `solid_cache:install`,
    `solid_queue:install` and `solid_cable:install` only for the gems that
    are dependencies of the new application, including a gem declared
    through `eval_gemfile`, as `gem("solid_cache")` or over several lines.

    *Viktor Schmidt*

*   Match partial or complete route paths literally when searching the routes page.

    *Andy Wang*

*   Print usable test rerun paths when the application directory contains regexp characters or shares a prefix with a sibling directory.

    *Andy Wang*

*   Show a readable error in `credentials:edit`, `credentials:show`,
    `credentials:fetch`, `encrypted:edit` and `encrypted:show` when the key has
    the wrong length.

    `credentials:edit` and `encrypted:edit` now fail before opening the
    editor, instead of failing when saving and losing the changes.
    `credentials:diff` prints the encrypted file, as it does when decryption
    fails for other reasons.

    *Dennis Paagman*

*   Detect Kamal in `bin/rails app:update`.

    The update command didn't pass `skip_kamal`, so it rendered config files
    as if every application deployed with Kamal. For applications without the
    `kamal` gem, that proposed commenting out `config.assume_ssl` and
    `config.force_ssl` in `config/environments/production.rb`.

    *Richard Desmarais*

*   Add `--update` option to the `bin/bundler-audit` script.

    *Julien ANNE*

## Rails 8.1.4.1 (November 03, 2026) ##

*   No changes.


## Rails 8.1.4 (September 24, 2026) ##

*   Include the offending value in the `secret_key_base=` error message.

    *Jean Boussier*

*   Load database config when a connection is absent from the shared section.

    `database_configuration` no longer raises `NoMethodError` when a shared
    config section is missing a subsection for a particular connection name.

    *Kenta Ishizaki*

*   Round-trip the `null: false` attribute modifier in `GeneratedAttribute#to_s`.

    `rails generate` now emits the `!` modifier for attributes with `null: false`,
    so the generated command string can be used to regenerate the same migration.

    *Kenta Ishizaki*

*   Fix infinite route reload when `after_routes_loaded` hooks access routes.

    The `:loading` state is now held across `after_routes_loaded` hooks, so a
    hook that touches routes no longer triggers a redundant reload.

    *Chedli Bourguiba*

*   Fix `LazyRouteSet` thrashing when `url_helpers` are included into `Object`.

    `method_missing` and `respond_to_missing?` now only trigger a route reload
    for methods ending in `_path` or `_url`, preventing every `respond_to?`
    call from re-entering the route loader.

    *Chedli Bourguiba*

*   Add `RoutesReloader#loaded` to check whether routes have been loaded.

    *Rafael Mendonça França*

*   Mark routes as loaded when the routes reloader executes standalone.

    `RoutesReloader#execute` now sets the load state to `loaded`, so calling
    it directly (outside of `execute_unless_loaded`) no longer leaves the
    reloader in a state where routes are considered unloaded.

    *Kenta Ishizaki*

*   Make mounted route helpers (e.g. `main_app`, engine mount proxies) trigger
    the lazy route load instead of raising `NoMethodError` when called before
    routes are drawn.

    Named url helpers already loaded routes on demand, but mounted helpers are
    only defined when `mount` runs during the route draw, so calling one first
    (in the console or a test) failed until something else drew the routes.

    *Abdelkader Boudih*

*   Make lazy route loading thread-safe.

    Since routes are drawn on the first request in environments where
    `config.eager_load` is `false` (development and test by default),
    concurrent first requests could dispatch against an empty or half-drawn
    route set, resulting in a 404 for a perfectly valid route. Route drawing
    is now synchronized: concurrent requests wait for the initial draw to
    complete and are then dispatched against the fully drawn route set.

    *grk*

*   Validate subcommand in `rails plugin` command.

    `rails plugin foo bar` silently ignored the invalid subcommand "foo"
    and proceeded to create a plugin named "bar". Now it prints an error
    and exits with status 1.

    Fixes #57430.

    *Ruy Rocha*

*   Prevent the internal development welcome route from being duplicated on route reloads.

    *Elliot Temple*


## Rails 8.1.3.1 (July 29, 2026) ##

*   No changes.


## Rails 8.1.3 (March 24, 2026) ##

*   Add `libvips` to generated `ci.yml`

    Conditionally adds `libvips` to `ci.yml`.

    *Steve Polito*


## Rails 8.1.2.1 (March 23, 2026) ##

*   No changes.


## Rails 8.1.2 (January 08, 2026) ##

*   Skip all system test files on app generation.

    *Eileen M. Uchitelle*

*   Fix `db:system:change` to correctly update Dockerfile base packages.

    *Josiah Smith*

*   Fix devcontainer volume mount when app name differs from folder name.

    *Rafael Mendonça França*

*   Fixed the `rails notes` command to properly extract notes in CSS files.

    *David White*

*   Fixed the default Dockerfile to properly include the `vendor/` directory during `bundle install`.

    *Zhong Sheng*


## Rails 8.1.1 (October 28, 2025) ##

*   Do not assume and force SSL in production by default when using Kamal, to allow for out of the box Kamal deployments.

    It is still recommended to assume and force SSL in production as soon as you can.

    *Jerome Dalbert*

## Rails 8.1.0 (October 22, 2025) ##

*   Suggest `bin/rails action_text:install` from Action Dispatch error page

    *Sean Doyle*

*   Remove deprecated `STATS_DIRECTORIES`.

    *Rafael Mendonça França*

*   Remove deprecated `bin/rake stats` command.

    *Rafael Mendonça França*

*   Remove deprecated `rails/console/methods.rb` file.

    *Rafael Mendonça França*

*   Don't generate system tests by default.

    Rails scaffold generator will no longer generate system tests by default. To enable this pass `--system-tests=true` or generate them with `bin/rails generate system_test name_of_test`.

    *Eileen M. Uchitelle*

*   Optionally skip bundler-audit.

    Skips adding the `bin/bundler-audit` & `config/bundler-audit.yml` if the gem is not installed when `bin/rails app:update` runs.

    Passes an option to `--skip-bundler-audit` when new apps are generated & adds that same option to the `--minimal` generator flag.

    *Jill Klang*

*   Show engine routes in `/rails/info/routes` as well.

    *Petrik de Heus*

*   Exclude `asset_path` configuration from Kamal `deploy.yml` for API applications.

    API applications don't serve assets, so the `asset_path` configuration in `deploy.yml`
    is not needed and can cause 404 errors on in-flight requests. The asset_path is now
    only included for regular Rails applications that serve assets.

    *Saiqul Haq*

*   Reverted the incorrect default `config.public_file_server.headers` config.

    If you created a new application using Rails `8.1.0.beta1`, make sure to regenerate
    `config/environments/production.rb`, or to manually edit the `config.public_file_server.headers`
    configuration to just be:

    ```ruby
    # Cache assets for far-future expiry since they are all digest stamped.
    config.public_file_server.headers = { "cache-control" => "public, max-age=#{1.year.to_i}" }
    ```

    *Jean Boussier*

*   Add command `rails credentials:fetch PATH` to get the value of a credential from the credentials file.

    ```bash
    $ bin/rails credentials:fetch kamal_registry.password
    ```

    *Matthew Nguyen*, *Jean Boussier*

*   Generate static BCrypt password digests in fixtures instead of dynamic ERB expressions.

    Previously, fixtures with password digest attributes used `<%= BCrypt::Password.create("secret") %>`,
    which regenerated the hash on each test run. Now generates a static hash with a comment
    showing how to recreate it.

    *Nate Smith*, *Cassia Scheffer*

*   Broaden the `.gitignore` entry when adding a credentials key to ignore all key files.

    *Greg Molnar*

*   Remove unnecessary `ruby-version` input from `ruby/setup-ruby`

    *TangRufus*

*   Add --reset option to bin/setup which will call db:reset as part of the setup.

    *DHH*

*   Add RuboCop cache restoration to RuboCop job in GitHub Actions workflow templates.

    *Lovro Bikić*

*   Skip generating mailer-related files in authentication generator if the application does
    not use ActionMailer

    *Rami Massoud*

*   Introduce `bin/ci` for running your tests, style checks, and security audits locally or in the cloud.

    The specific steps are defined by a new DSL in `config/ci.rb`.

    ```ruby
    ActiveSupport::ContinuousIntegration.run do
      step "Setup", "bin/setup --skip-server"
      step "Style: Ruby", "bin/rubocop"
      step "Security: Gem audit", "bin/bundler-audit"
      step "Tests: Rails", "bin/rails test test:system"
    end
    ```

    Optionally use [gh-signoff](https://github.com/basecamp/gh-signoff) to
    set a green PR status - ready for merge.

    *Jeremy Daer*, *DHH*

*   Generate session controller tests when running the authentication generator.

    *Jerome Dalbert*

*   Add bin/bundler-audit and config/bundler-audit.yml for discovering and managing known security problems with app gems.

    *DHH*

*   Rails no longer generates a `bin/bundle` binstub when creating new applications.

    The `bin/bundle` binstub used to help activate the right version of bundler.
    This is no longer necessary as this mechanism is now part of Rubygem itself.

    *Edouard Chin*

*   Add a `SessionTestHelper` module with `sign_in_as(user)` and `sign_out` test helpers when
    running `rails g authentication`. Simplifies authentication in integration tests.

    *Bijan Rahnema*

*   Rate limit password resets in authentication generator

    This helps mitigate abuse from attackers spamming the password reset form.

    *Chris Oliver*

*   Update `rails new --minimal` option

    Extend the `--minimal` flag to exclude recently added features:
    `skip_brakeman`, `skip_ci`, `skip_docker`, `skip_kamal`, `skip_rubocop`, `skip_solid` and `skip_thruster`.

    *eelcoj*

*   Add `application-name` metadata to application layout

    The following metatag will be added to `app/views/layouts/application.html.erb`

    ```html
    <meta name="application-name" content="Name of Rails Application">
    ```

    *Steve Polito*

*   Use `secret_key_base` from ENV or credentials when present locally.

    When ENV["SECRET_KEY_BASE"] or
    `Rails.application.credentials.secret_key_base` is set for test or
    development, it is used for the `Rails.config.secret_key_base`,
    instead of generating a `tmp/local_secret.txt` file.

    *Petrik de Heus*

*   Introduce `RAILS_MASTER_KEY` placeholder in generated ci.yml files

    *Steve Polito*

*   Colorize the Rails console prompt even on non standard environments.

    *Lorenzo Zabot*

*   Don't enable YJIT in development and test environments

    Development and test environments tend to reload code and redefine methods (e.g. mocking),
    hence YJIT isn't generally faster in these environments.

    *Ali Ismayilov*, *Jean Boussier*

*   Only include PermissionsPolicy::Middleware if policy is configured.

    *Petrik de Heus*

Please check [8-0-stable](https://github.com/rails/rails/blob/8-0-stable/railties/CHANGELOG.md) for previous changes.
