#!/usr/bin/env bash
set -euo pipefail

run_rake_suites() {
  local failed=0
  for task in "$@"; do
    bundle exec rake "$task" || failed=1
  done
  return "$failed"
}

case "$1" in
  frameworks)
    bundle exec rake activerecord:db:postgresql:rebuild
    run_rake_suites actioncable:test actionmailbox:test actionmailer:test actionpack:test \
      actiontext:test actionview:test activejob:test activemodel:test activestorage:test activesupport:test
    ;;
  guides)
    # Resolve released Rails with the same Bundler settings as the inline
    # templates so Ruby can find those default-gem versions before setup.
    (
      guide_bundle=$(mktemp -d)
      trap 'rm -rf -- "$guide_bundle"' EXIT
      cd "$guide_bundle"
      printf '%s\n' 'source "https://rubygems.org"' 'gem "rails"' > Gemfile
      BUNDLE_PATH__SYSTEM=true bundle install --jobs 4
    )
    cd guides
    bundle exec rake test
    ;;
  databases)
    bundle exec rake activerecord:db:rebuild
    run_rake_suites activerecord:mysql2:test activerecord:trilogy:test activerecord:postgresql:test activerecord:sqlite3:test \
      activerecord:mysql2:integration activerecord:trilogy:integration activerecord:postgresql:integration activerecord:sqlite3:integration
    ;;
  railties|rack-2|rack-3.0|rack-head)
    bundle exec rake activerecord:db:rebuild
    status=0
    if [[ $1 == rack-* && ${RAILTIES_SHARD:-0} == 0 ]]; then
      bundle exec rake actionpack:test || status=1
    fi
    if [[ -n ${RAILTIES_SHARD:-} ]]; then
      export BUILDKITE_PARALLEL_JOB_COUNT=3 BUILDKITE_PARALLEL_JOB="$RAILTIES_SHARD"
    fi
    # Rails' CI supplies a terminal, which the IRB prompt tests expect.
    TERM=xterm-256color script --quiet --return --command 'cd railties && bundle exec rake test' /dev/null || status=1
    exit "$status"
    ;;
  mariadb|mysql-5.7)
    bundle exec rake activerecord:db:mysql:rebuild
    run_rake_suites activerecord:mysql2:test activerecord:trilogy:test
    ;;
  mysql-prepared)
    export MYSQL_PREPARED_STATEMENTS=true
    bundle exec rake activerecord:db:mysql:rebuild activerecord:mysql2:test
    ;;
  sqlite-memory)
    run_rake_suites activerecord:sqlite3_mem:test activerecord:sqlite3_mem:integration
    ;;
  activejob-integration)
    bundle exec rake activejob:integration
    ;;
  actionpack-isolated)
    bundle exec rake actionpack:isolated
    ;;
  javascript)
    # The upstream browser runner selects Sauce Labs when CI is set.
    cd actioncable
    unset CI
    bundle exec rake test:integration
    ;;
  lint)
    bundle exec rubocop --parallel
    bundle exec tools/railspect changelogs .
    bundle exec tools/railspect configuration .
    (cd guides && bundle exec rake guides:lint)
    ;;
  git-install)
    application_dir=$(mktemp -d)
    trap 'rm -rf -- "$application_dir"' EXIT
    cd "$application_dir"
    cat > Gemfile <<'RUBY'
source "https://rubygems.org"

gem "rails", git: ENV.fetch("RAILS_GIT_SOURCE"), ref: ENV.fetch("RAILS_GIT_REF")
gem "sqlite3", ">= 2.1"
gem "propshaft"
gem "puma"
RUBY
    bundle config set --local path "$PWD/bundle"
    bundle install
    bundle exec rails new demo --minimal --api --skip-bundle --skip-git --skip-docker
    cp Gemfile Gemfile.lock demo/
    cp -R .bundle demo/
    cd demo
    bundle exec ruby bin/rails generate scaffold Post title:string
    bundle exec ruby bin/rails db:migrate
    bundle exec ruby bin/rails runner - <<'RUBY'
Post.insert_all!(32.times.map { |i| { title: "Post #{i}" } })
result = Post.with_connection { |db| db.select_all("SELECT title FROM posts ORDER BY id") }
abort "Incorrect Rails query result" unless result.to_a.last.fetch("title") == "Post 31"
session = ActionDispatch::Integration::Session.new(Rails.application)
session.host! "localhost"
session.get("/posts/#{Post.last.id}")
abort "Incorrect route response" unless session.response.status == 200 && session.response.parsed_body.fetch("title") == "Post 31"
puts "Rails #{Rails.version} generated application ran with the pinned Git bundle"
RUBY
    ;;
  *)
    printf 'Unknown CI suite: %s\n' "$1" >&2
    exit 2
    ;;
esac
