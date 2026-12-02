# frozen_string_literal: true

# Run with `bundle exec ruby --yjit tools/benchmarks/journey_recognition.rb`.
# For a comparison, run the same script by absolute path from another Rails checkout.

require "action_controller/railtie"
require "json"

routes = ActionDispatch::Routing::RouteSet.new
app = ->(_env) { [200, {}, ["ok"]] }
routes.draw do
  get "/", to: app
  get "/up", to: app
  get "/projects", to: app
  get "/projects/:name", to: app
  get "/projects/:project_id/tasks/:id", to: app
  get "/packages/:id/info", to: app, constraints: { id: /[^\/]+/ }
  get "/teams/:id", to: app
  get "/teams/new", to: app
  mount app, at: "/service"
end
routes.eager_load!

cases = {
  "root" => ["/", 1],
  "index" => ["/projects", 1],
  "nested" => ["/projects/12/tasks/34.json", 1],
  "ambiguous" => ["/teams/new", 2],
  "constrained" => ["/packages/name.with.periods/info", 1],
  "mounted" => ["/service/v3/widgets/34/details", 1],
  "missing" => ["/projects/12/widgets/34/details", 0],
  "unrecognized" => ["/missing/module/12/items/34/details.xml", 0]
}
iterations = Integer(ENV.fetch("ITERATIONS", 250_000))
repeats = Integer(ENV.fetch("REPEATS", 7))
warmup = Integer(ENV.fetch("WARMUP", 30_000))
raise ArgumentError, "ITERATIONS, REPEATS, and WARMUP must be positive" unless [iterations, repeats, warmup].all?(&:positive?)

clock = Process::CLOCK_MONOTONIC

cases.each do |name, (path, expected_matches)|
  env = Rack::MockRequest.env_for(path)
  request = ActionDispatch::Request.new(env)
  matches = 0
  routes.router.recognize(request) { matches += 1 }
  raise "unexpected route count at #{path}: #{matches}" unless matches == expected_matches
  warmup.times { routes.router.recognize(request) { } }

  repeats.times do |round|
    GC.start
    allocations_before = GC.stat(:total_allocated_objects)
    started_at = Process.clock_gettime(clock)
    iterations.times { routes.router.recognize(request) { } }
    elapsed = Process.clock_gettime(clock) - started_at
    allocations = GC.stat(:total_allocated_objects) - allocations_before
    puts JSON.generate(
      sample: name,
      round: round + 1,
      ns_per_recognition: elapsed * 1_000_000_000 / iterations,
      allocations_per_recognition: allocations.fdiv(iterations),
    )
  end
end
