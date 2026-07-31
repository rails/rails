*   Add `:capybara` support for `config.action_mailer.dom_testing_assertions`

    Setting `:capybara` integrates with `Capybara::Minitest::Assertions`

    *Sean Doyle*

*   Introduce `config.action_mailer.dom_testing_assertions`

    Adds support for `:rails_dom_testing` to support `Rails::Dom::Testing::Assertions` and `:none`.
    Defaults to with `:rails_dom_testing`.

    *Sean Doyle*

*   Fix `ActionMailer::TestCase` and synchronous email assertions in apps that
    do not use Active Job.

    The Active Job railtie still adds the helpers for enqueued emails automatically.
    To use these helpers outside a Rails application, require `active_job`.
    Then call `ActionMailer::TestHelper.prepend(ActiveJob::ActionMailerTestHelper)`.

    *Thomas Klemm*

*   Don't run deliver callbacks when the mailer action didn't call `mail`.

    Previously, if a `before_action` halted the action or the action returned
    without calling `mail`, no email was sent but `before_deliver`,
    `around_deliver` and `after_deliver` callbacks still ran.

    *Bastin*

*   Action Mailer no longer have a hard dependency on Active Job.

    If using Action Mailer standalone, as in outside Rails, and depend on the
    `deliver_later` feature, you may need to add Active Job in your Gemfile.

    *Jean Boussier*

*   Raise when `ActionMailer.deliver_all_later` is called with a message that was already accessed.

    Previously, the messages were enqueued and any local changes were silently lost,
    while `deliver_later` raises in the same situation.

    *Bastin*

*   Add support for `config.action_mailer.raise_on_missing_callback_actions`
    when using `_deliver` callbacks with `only:` and `except:` options.

    *Iaroslav*

*   Add `assert_part` and `assert_no_part` to `ActionMailer::TestCase`

    ```ruby
    test "assert MyMailer.welcome HTML and text parts" do
      mail = MyMailer.welcome("Hello, world")

      assert_part :text, mail do |text|
        assert_includes text, "Hello, world"
      end
      assert_part :html, mail do |html|
        assert_dom html.root, "p", "Hello, world"
      end
    end
    ```

    *Sean Doyle*

Please check [8-1-stable](https://github.com/rails/rails/blob/8-1-stable/actionmailer/CHANGELOG.md) for previous changes.
