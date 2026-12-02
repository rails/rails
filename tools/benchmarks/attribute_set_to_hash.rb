# frozen_string_literal: true

# Run with `bundle exec ruby --yjit tools/benchmarks/attribute_set_to_hash.rb`.
# For a comparison, run the same script by absolute path from another Rails checkout.

require "active_model"
require "active_model/attribute_set"
require "json"

integer = ActiveModel::Type::Integer.new
string = ActiveModel::Type::String.new
values = (1..80).to_h { |n| ["column_#{n}", n.to_s] }
types = (1..90).to_h { |n| ["column_#{n}", n.odd? ? integer : string] }
builder = ActiveModel::AttributeSet::Builder.new(types)
short_values = values.first(12).to_h
short_builder = ActiveModel::AttributeSet::Builder.new(types.first(12).to_h)
partial_values = short_values.to_a.reverse.to_h
wide = builder.build_from_database(values)
narrow = short_builder.build_from_database(short_values)

cases = {
  "warm_wide" => [12_000, proc { wide.to_h }],
  "warm_narrow" => [40_000, proc { narrow.to_h }],
  "cold_wide" => [2_000, proc { builder.build_from_database(values).to_h }],
  "cold_partial" => [5_000, proc { builder.build_from_database(partial_values).to_h }],
}

raise "wide case is incorrect" unless cases.fetch("cold_wide").last.call.size == 80
raise "partial case is incorrect" unless cases.fetch("cold_partial").last.call.keys == partial_values.keys

cases.each do |name, (iterations, operation)|
  2_000.times(&operation)
  3.times do |sample|
    GC.start
    allocations_before = GC.stat(:total_allocated_objects)
    started_at = Process.clock_gettime(Process::CLOCK_MONOTONIC)
    iterations.times(&operation)
    elapsed = Process.clock_gettime(Process::CLOCK_MONOTONIC) - started_at
    allocations = GC.stat(:total_allocated_objects) - allocations_before
    puts JSON.generate(
      sample: name,
      round: sample + 1,
      ns_per_conversion: elapsed * 1_000_000_000 / iterations,
      allocations_per_conversion: allocations.fdiv(iterations),
    )
  end
end
