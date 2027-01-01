# frozen_string_literal: true

require "cases/helper"
require "models/book"
require "models/categorization"
require "models/club"
require "models/company"
require "models/contract"
require "models/edge"
require "models/organization"
require "models/possession"
require "models/author"
require "models/topic"
require "models/reply"
require "models/numeric_data"
require "models/need_quoting"
require "models/minivan"
require "models/speedometer"
require "models/ship_part"
require "models/treasure"
require "models/developer"
require "models/post"
require "models/comment"
require "models/rating"
require "models/too_long_table_name"
require "support/stubs/strong_parameters"
require "support/async_helper"
require "models/cpk"

class CalculationsTest < ActiveRecord::TestCase
  include AsyncHelper

  fixtures :companies, :accounts, :authors, :author_addresses, :topics, :speedometers, :minivans, :books, :posts, :comments, :cpk_books, :cpk_orders

  def test_should_sum_field
    assert_equal 318, Account.sum(:credit_limit)
    assert_async_equal 318, Account.async_sum(:credit_limit)
  end

  def test_should_sum_arel_attribute
    assert_equal 318, Account.sum(Account.arel_table[:credit_limit])
    assert_async_equal 318, Account.async_sum(Account.arel_table[:credit_limit])
  end

  def test_should_sum_with_qualified_name_on_loaded
    accounts = Account.all

    assert_not_predicate accounts, :loaded?
    assert_equal 318, accounts.sum("accounts.credit_limit")

    accounts.load

    assert_predicate accounts, :loaded?
    assert_equal 318, accounts.sum("accounts.credit_limit")
  end

  def test_should_count_with_group_by_qualified_name_on_loaded
    accounts = Account.group("accounts.id")

    expected = { 1 => 1, 2 => 1, 3 => 1, 4 => 1, 5 => 1, 6 => 1 }

    assert_not_predicate accounts, :loaded?
    assert_equal expected, accounts.count

    accounts.load

    assert_predicate accounts, :loaded?
    assert_equal expected, accounts.count
  end

  def test_should_average_field
    assert_equal 53.0, Account.average(:credit_limit)
    assert_async_equal 53.0, Account.async_average(:credit_limit)
  end

  def test_should_average_arel_attribute
    assert_equal 53.0, Account.average(Account.arel_table[:credit_limit])
    assert_async_equal 53.0, Account.async_average(Account.arel_table[:credit_limit])
  end

  def test_should_average_distinct_field
    Account.delete_all
    Account.create!(firm_id: 1, credit_limit: 50)
    Account.create!(firm_id: 1, credit_limit: 50)
    Account.create!(firm_id: 1, credit_limit: 60)

    assert_equal 55, Account.where(firm_id: 1).distinct.average(:credit_limit)
    assert_equal({ 1 => 55 }, Account.where(firm_id: 1).group(:firm_id).distinct.average(:credit_limit))
  end

  def test_should_resolve_aliased_attributes
    assert_equal 318, Account.sum(:available_credit)
  end

  def test_should_return_decimal_average_of_integer_field
    value = Account.average(:id)

    assert_equal 3.5, value
    assert_instance_of BigDecimal, value
  end

  def test_should_return_integer_average_if_db_returns_such
    value = Book.average(:status)

    assert_equal 1.0, value
    assert_instance_of BigDecimal, value
  end

  def test_should_return_float_average_if_db_returns_such
    NumericData.create!(temperature: 37.5)
    value = NumericData.average(:temperature)

    assert_equal 37.5, value
    assert_instance_of Float, value

    if current_adapter?(:PostgreSQLAdapter, :SQLite3Adapter)
      NumericData.create!(temperature: "Infinity")
      value = NumericData.average(:temperature)

      assert_equal Float::INFINITY, value
      assert_instance_of Float, value
    end
  end

  def test_should_return_decimal_average_if_db_returns_such
    NumericData.create!([{ bank_balance: 37.50 }, { bank_balance: 37.45 }])
    value = NumericData.average(:bank_balance)

    assert_equal 37.475, value
    assert_instance_of BigDecimal, value
  end

  def test_should_return_nil_as_average
    assert_nil NumericData.average(:bank_balance)
  end

  def test_should_get_maximum_of_field
    assert_equal 60, Account.maximum(:credit_limit)
    assert_async_equal 60, Account.async_maximum(:credit_limit)
  end

  def test_should_get_maximum_of_arel_attribute
    assert_equal 60, Account.maximum(Account.arel_table[:credit_limit])
    assert_async_equal 60, Account.async_maximum(Account.arel_table[:credit_limit])
  end

  def test_should_get_maximum_of_field_with_include
    relation = Account.where("companies.name != 'Summit'").references(:companies).includes(:firm)
    assert_equal 55, relation.maximum(:credit_limit)
    assert_async_equal 55, relation.async_maximum(:credit_limit)
  end

  def test_should_get_maximum_of_arel_attribute_with_include
    assert_equal 55, Account.where("companies.name != 'Summit'").references(:companies).includes(:firm).maximum(Account.arel_table[:credit_limit])
  end

  def test_should_get_minimum_of_field
    assert_equal 50, Account.minimum(:credit_limit)
    assert_async_equal 50, Account.async_minimum(:credit_limit)
  end

  def test_should_get_minimum_of_arel_attribute
    assert_equal 50, Account.minimum(Account.arel_table[:credit_limit])
    assert_async_equal 50, Account.async_minimum(Account.arel_table[:credit_limit])
  end

  def test_should_group_by_field
    c = Account.group(:firm_id).sum(:credit_limit)
    [1, 6, 2].each do |firm_id|
      assert_includes c.keys, firm_id, "Group #{c.inspect} does not contain firm_id #{firm_id}"
    end
    assert_async_equal c, Account.group(:firm_id).async_sum(:credit_limit)
  end

  def test_should_group_by_arel_attribute
    c = Account.group(Account.arel_table[:firm_id]).sum(:credit_limit)
    [1, 6, 2].each do |firm_id|
      assert_includes c.keys, firm_id, "Group #{c.inspect} does not contain firm_id #{firm_id}"
    end
  end

  def test_should_group_by_multiple_fields
    c = Account.group("firm_id", :credit_limit).count(:all)
    [ [nil, 50], [1, 50], [6, 50], [6, 55], [9, 53], [2, 60] ].each { |firm_and_limit| assert_includes c.keys, firm_and_limit }
  end

  def test_should_group_by_multiple_fields_when_table_name_is_too_long
    2.times do
      TooLongTableName.create!(
        toooooooo_long_a_id: 1,
        toooooooo_long_b_id: 2
      )
    end

    res = TooLongTableName.group(:toooooooo_long_a_id, :toooooooo_long_b_id).count

    assert_equal({ [1, 2] => 2 }, res)
  end

  def test_should_group_by_multiple_fields_having_functions
    c = Topic.group(:author_name, "COALESCE(type, title)").count(:all)
    assert_equal 1, c[["Carl", "The Third Topic of the day"]]
    assert_equal 1, c[["Mary", "Reply"]]
    assert_equal 1, c[["David", "The First Topic"]]
    assert_equal 1, c[["Carl", "Reply"]]
  end

  def test_should_group_by_summed_field
    expected = { nil => 50, 1 => 50, 2 => 60, 6 => 105, 9 => 53 }
    assert_equal expected, Account.group(:firm_id).sum(:credit_limit)
  end

  def test_should_group_by_distinct_summed_field
    Account.delete_all
    Account.create!(firm_id: 1, credit_limit: 50)
    Account.create!(firm_id: 1, credit_limit: 50)
    Account.create!(firm_id: 1, credit_limit: 60)

    assert_equal 110, Account.where(firm_id: 1).distinct.sum(:credit_limit)
    assert_equal({ 1 => 110 }, Account.where(firm_id: 1).group(:firm_id).distinct.sum(:credit_limit))
  end

  def test_group_by_multiple_same_field
    accounts = Account.group(:firm_id)

    expected = {
      nil => 50,
      1 => 50,
      2 => 60,
      6 => 105,
      9 => 53
    }
    assert_equal expected, accounts.sum(:credit_limit)
    result = assert_deprecated(/`ActiveRecord::Relation#uniq!` is deprecated/, ActiveRecord.deprecator) do
      accounts.merge!(accounts).uniq!(:group).sum(:credit_limit)
    end
    assert_equal expected, result

    expected = {
      nil => 50,
      1 => 50,
      2 => 60,
      6 => 55,
      9 => 53
    }

    assert_equal expected, accounts.merge!(accounts).maximum(:credit_limit)

    expected = {
      nil => 50,
      1 => 50,
      2 => 60,
      6 => 50,
      9 => 53
    }

    assert_equal expected, accounts.merge!(accounts).minimum(:credit_limit)
  end

  def test_should_generate_valid_sql_with_joins_and_group
    assert_nothing_raised do
      AuditLog.joins(:developer).group(:id).count
    end
  end

  def test_should_calculate_against_given_relation
    developer = Developer.create!(name: "developer")
    developer.audit_logs.create!(message: "first log")
    developer.audit_logs.create!(message: "second log")

    c = developer.audit_logs.joins(:developer).group(:id).count

    assert_equal developer.audit_logs.count, c.size
    developer.audit_logs.each do |log|
      assert_equal 1, c[log.id]
    end
  end

  def test_should_not_use_alias_for_grouped_field
    assert_queries_match(/GROUP BY #{Regexp.escape(quote_table_name("accounts.firm_id"))}/i) do
      c = Account.group(:firm_id).order("accounts_firm_id").sum(:credit_limit)
      assert_equal [1, 2, 6, 9], c.keys.compact
    end
  end

  def test_should_order_by_grouped_field
    c = Account.group(:firm_id).order("firm_id").sum(:credit_limit)
    assert_equal [1, 2, 6, 9], c.keys.compact
  end

  def test_should_order_by_calculation
    c = Account.group(:firm_id).order("sum_credit_limit desc, firm_id").sum(:credit_limit)
    assert_equal [105, 60, 53, 50, 50], c.keys.collect { |k| c[k] }
    assert_equal [6, 2, 9, 1], c.keys.compact
  end

  def test_should_limit_calculation
    c = Account.where("firm_id IS NOT NULL").group(:firm_id).order("firm_id").limit(2).sum(:credit_limit)
    assert_equal [1, 2], c.keys.compact
  end

  def test_should_limit_calculation_with_offset
    c = Account.where("firm_id IS NOT NULL").group(:firm_id).order("firm_id").
     limit(2).offset(1).sum(:credit_limit)
    assert_equal [2, 6], c.keys.compact
  end

  def test_order_should_apply_before_count
    accounts = Account.order(id: :desc).limit(4)

    assert_equal 4, accounts.count(:firm_id)
    assert_equal 4, accounts.select(:firm_id).count
  end

  def test_limit_should_apply_before_count
    accounts = Account.order(:id).limit(4)

    assert_equal 3, accounts.count(:firm_id)
    assert_equal 3, accounts.select(:firm_id).count
  end

  def test_limit_should_apply_before_count_arel_attribute
    accounts = Account.order(:id).limit(4)

    firm_id_attribute = Account.arel_table[:firm_id]
    assert_equal 3, accounts.count(firm_id_attribute)
    assert_equal 3, accounts.select(firm_id_attribute).count
  end

  def test_count_should_shortcut_with_limit_zero
    accounts = Account.limit(0)

    assert_no_queries do
      assert_equal 0, accounts.count
      assert_async_equal 0, accounts.async_count
    end
  end

  def test_limit_is_kept
    queries = capture_sql { Account.limit(1).count }
    assert_equal 1, queries.length
    assert_match(/LIMIT/, queries.first)
  end

  def test_offset_is_kept
    queries = capture_sql { Account.offset(1).count }
    assert_equal 1, queries.length
    assert_match(/OFFSET/, queries.first)
  end

  def test_limit_with_offset_is_kept
    queries = capture_sql { Account.limit(1).offset(1).count }
    assert_equal 1, queries.length
    assert_match(/LIMIT/, queries.first)
    assert_match(/OFFSET/, queries.first)
  end

  def test_no_limit_no_offset
    queries = capture_sql { Account.count }
    assert_equal 1, queries.length
    assert_no_match(/LIMIT/, queries.first)
    assert_no_match(/OFFSET/, queries.first)
  end

  def test_no_order_by_when_counting_all
    queries = capture_sql { Account.order(id: :desc).limit(10).count }
    assert_equal 1, queries.length
    assert_no_match(/ORDER BY/, queries.first)
  end

  def test_count_with_fallback_order
    posts = Post.fallback_order(:title)
    queries = capture_sql { assert_equal 11, posts.count }

    assert_equal 1, queries.length
    assert_no_match(/ORDER BY/, queries.first)
    assert_equal [Post.arel_table[:title].asc], posts.fallback_order_values
  end

  def test_sum_with_fallback_order
    queries = capture_sql { assert_equal 318, Account.fallback_order(:firm_id).sum(:credit_limit) }

    assert_equal 1, queries.length
    assert_no_match(/ORDER BY/, queries.first)
  end

  def test_count_with_fallback_order_and_limit
    queries = capture_sql { assert_equal 4, Account.fallback_order(:firm_id).limit(4).count }

    assert_equal 1, queries.length
    assert_no_match(/ORDER BY/, queries.first)
  end

  def test_distinct_count_with_fallback_order_and_custom_select
    accounts = Account.distinct.select(:credit_limit).fallback_order(:firm_id)
    assert_equal 4, accounts.count(:all)
  end

  def test_distinct_count_with_fallback_order_and_limit
    assert_no_queries_match(/ORDER BY/) do
      assert_equal 4, Account.distinct.fallback_order(:firm_id).limit(4).count
      assert_equal 3, Post.joins(:comments).distinct.fallback_order(:title).limit(3).count
    end
  end

  def test_count_with_eager_loading_and_fallback_order
    posts = Post.includes(:comments).references(:comments).fallback_order("comments.id")
    queries = capture_sql { assert_equal 11, posts.count }

    assert_equal 1, queries.length
    assert_no_match(/ORDER BY/, queries.first)
  end

  def test_distinct_count_with_eager_loading_and_fallback_order_and_custom_select
    posts = Post.includes(:comments).references(:comments).select(:id, :title).distinct.fallback_order("comments.id")
    assert_equal 11, posts.count
  end

  def test_grouped_count_preserves_fallback_order
    queries = capture_sql do
      assert_equal({ 9 => 1 }, Account.where.not(firm_id: nil).group(:firm_id).fallback_order(firm_id: :desc).limit(1).count)
    end

    assert_equal 1, queries.length
    assert_match(/ORDER BY/, queries.first)
  end

  def test_count_on_invalid_columns_raises
    error = assert_raises(ActiveRecord::StatementInvalid) do
      Account.select("credit_limit, firm_name").count
    end

    assert_match %r{accounts}i, error.sql
    assert_match "credit_limit, firm_name", error.sql
  end

  def test_apply_distinct_in_count
    queries = capture_sql do
      Account.distinct.count
      Account.group(:firm_id).distinct.count
    end

    queries.each do |query|
      assert_match %r{\ASELECT(?! DISTINCT) COUNT\(DISTINCT\b}, query
    end
  end

  def test_count_with_eager_loading_and_custom_order
    posts = Post.includes(:comments).order("comments.id")
    assert_queries_count(1) { assert_equal 11, posts.count }
    assert_queries_count(1) { assert_equal 11, posts.count(:all) }
  end

  def test_count_with_eager_loading_and_custom_select_and_order
    posts = Post.includes(:comments).order("comments.id").select(:type)
    assert_queries_count(1) { assert_equal 11, posts.count }
    assert_queries_count(1) { assert_equal 11, posts.count(:all) }
  end

  def test_count_with_eager_loading_and_custom_order_and_distinct
    posts = Post.includes(:comments).order("comments.id").distinct
    assert_queries_count(1) { assert_equal 11, posts.count }
    assert_queries_count(1) { assert_equal 11, posts.count(:all) }
  end

  def test_distinct_count_all_with_custom_select_and_order
    accounts = Account.distinct.select("credit_limit % 10").order(Arel.sql("credit_limit % 10"))
    assert_queries_count(1) { assert_equal 3, accounts.count(:all) }
    assert_queries_count(1) { assert_equal 3, accounts.load.size }
  end

  def test_distinct_count_with_order
    assert_queries_match(/\ASELECT COUNT\(DISTINCT #{Regexp.escape(quote_table_name("accounts.id"))}\)/i) do
      assert_equal 6, Account.distinct.order(:firm_id).count
    end
  end

  def test_distinct_joins_count_with_order
    assert_queries_match(/\ASELECT COUNT\(DISTINCT #{Regexp.escape(quote_table_name("posts.id"))}\)/i) do
      assert_equal 5, Post.joins(:comments).distinct.order(:title).count
    end
  end

  def test_distinct_count_with_order_and_limit
    assert_equal 4, Account.distinct.order(:firm_id).limit(4).count
  end

  def test_distinct_count_with_order_and_offset
    assert_equal 4, Account.distinct.order(:firm_id).offset(2).count
  end

  def test_distinct_count_with_order_and_limit_and_offset
    assert_equal 4, Account.distinct.order(:firm_id).limit(4).offset(2).count
  end

  def test_distinct_joins_count_with_order_and_limit
    assert_equal 3, Account.joins(:firm).distinct.order(:firm_id).limit(3).count
  end

  def test_distinct_joins_count_with_order_and_offset
    assert_equal 3, Account.joins(:firm).distinct.order(:firm_id).offset(2).count
  end

  def test_distinct_joins_count_with_order_and_limit_and_offset
    assert_equal 3, Account.joins(:firm).distinct.order(:firm_id).limit(3).offset(2).count
  end

  def test_distinct_count_with_order_and_limit_uses_primary_key_in_subquery
    assert_queries_match(/\(SELECT DISTINCT #{Regexp.escape(quote_table_name("accounts.id"))} AS count_column FROM/i) do
      assert_equal 4, Account.distinct.order(:firm_id).limit(4).offset(2).count
    end

    assert_queries_match(/\(SELECT DISTINCT #{Regexp.escape(quote_table_name("posts.id"))} AS count_column FROM/i) do
      assert_equal 3, Post.joins(:comments).distinct.order(:title).limit(3).offset(1).count
    end
  end

  def test_distinct_count_with_order_and_custom_select
    assert_equal 4, Account.distinct.select(:credit_limit).order(:firm_id).count
    assert_equal 4, Account.distinct.select(:credit_limit).order(:firm_id).count(:all)
    assert_equal 2, Account.distinct.select(:credit_limit).order(:firm_id).limit(2).count(:all)
  end

  def test_distinct_count_with_order_and_from
    accounts = Account.from("(SELECT credit_limit FROM accounts) accounts").distinct.order(:credit_limit)
    assert_equal 4, accounts.count
    assert_equal 2, accounts.limit(2).count
  end

  def test_distinct_count_for_model_without_primary_key
    Edge.delete_all
    Edge.insert_all!([{ source_id: 1, sink_id: 2 }, { source_id: 2, sink_id: 3 }])

    assert_equal 2, Edge.distinct.count
    assert_equal 1, Edge.distinct.limit(1).count
  end

  def test_distinct_count_with_order_for_model_without_primary_key
    Edge.delete_all
    Edge.insert_all!([{ source_id: 1, sink_id: 2 }, { source_id: 2, sink_id: 3 }])

    assert_equal 2, Edge.distinct.order(:source_id).count
    assert_equal 1, Edge.distinct.order(:source_id).limit(1).count
  end

  def test_distinct_joins_count_with_group_by
    expected = { nil => 4, 1 => 1, 2 => 1, 4 => 1, 5 => 1, 7 => 1 }
    assert_equal expected, Post.left_joins(:comments).group(:post_id).distinct.count(:author_id)
    assert_equal expected, Post.left_joins(:comments).group(:post_id).distinct.select(:author_id).count
    assert_equal expected, Post.left_joins(:comments).group(:post_id).count("DISTINCT posts.author_id")
    assert_equal expected, Post.left_joins(:comments).group(:post_id).select("DISTINCT posts.author_id").count

    expected = { nil => 6, 1 => 1, 2 => 1, 4 => 1, 5 => 1, 7 => 1 }
    assert_equal expected, Post.left_joins(:comments).group(:post_id).distinct.count(:all)
    assert_equal expected, Post.left_joins(:comments).group(:post_id).distinct.select(:author_id).count(:all)
  end

  def test_distinct_count_with_group_by_and_order_and_limit
    assert_equal({ 6 => 2 }, Account.group(:firm_id).distinct.order("1 DESC").limit(1).count)
  end

  def test_count_for_a_composite_primary_key_model
    book = cpk_books(:cpk_great_author_first_book)
    assert_equal(1, Cpk::Book.where(author_id: book.author_id, id: book.id).count)
  end

  def test_distinct_count_for_a_composite_primary_key_model
    assert_equal(Cpk::Book.count, Cpk::Book.distinct.count)

    book = cpk_books(:cpk_great_author_first_book)
    assert_equal(1, Cpk::Book.where(author_id: book.author_id, id: book.id).distinct.count)
  end

  def test_distinct_count_with_limit_for_a_composite_primary_key_model
    assert_equal(2, Cpk::Book.distinct.limit(2).count)
  end

  def test_distinct_count_with_order_for_a_composite_primary_key_model
    assert_equal(Cpk::Book.count, Cpk::Book.distinct.order(:title).count)
    assert_equal(2, Cpk::Book.distinct.order(:title).limit(2).count)
  end

  def test_group_by_count_for_a_composite_primary_key_model
    book = cpk_books(:cpk_great_author_first_book)
    expected = { book.author_id => Cpk::Book.where(author_id: book.author_id).count }
    assert_equal(expected, Cpk::Book.where(author_id: book.author_id).group(:author_id).count)
  end

  def test_count_for_a_composite_primary_key_model_with_includes_and_references
    assert_equal Cpk::Book.count, Cpk::Book.includes(:chapters).references(:chapters).count
  end

  def test_group_by_a_belongs_to_association_with_a_composite_primary_key_model
    order = cpk_orders(:cpk_book_order_1)
    books = Cpk::Book.where(shop_id: order.shop_id, order_id: order.id)
    assert_predicate books, :any?

    result = books.group(:order).count

    assert_equal({ order => books.count }, result)
  end

  def test_should_group_by_summed_field_having_condition
    c = Account.group(:firm_id).having("sum(credit_limit) > 50").sum(:credit_limit)
    assert_nil        c[1]
    assert_equal 105, c[6]
    assert_equal 60,  c[2]
  end

  def test_should_group_by_summed_field_having_condition_from_select
    skip unless current_adapter?(:Mysql2Adapter, :TrilogyAdapter, :SQLite3Adapter)
    c = Account.select("MIN(credit_limit) AS min_credit_limit").group(:firm_id).having("min_credit_limit > 50").sum(:credit_limit)
    assert_nil       c[1]
    assert_equal 60, c[2]
    assert_equal 53, c[9]
  end

  def test_should_group_by_summed_association
    c = Account.group(:firm).sum(:credit_limit)
    assert_equal 50,   c[companies(:first_firm)]
    assert_equal 105,  c[companies(:rails_core)]
    assert_equal 60,   c[companies(:first_client)]
  end

  def test_should_sum_field_with_conditions
    assert_equal 105, Account.where("firm_id = 6").sum(:credit_limit)
  end

  def test_should_return_zero_if_sum_conditions_return_nothing
    assert_equal 0, Account.where("1 = 2").sum(:credit_limit)
    assert_equal 0, companies(:rails_core).companies.where("1 = 2").sum(:id)
  end

  def test_sum_should_return_valid_values_for_decimals
    NumericData.create(bank_balance: 19.83)
    assert_equal 19.83, NumericData.sum(:bank_balance)
  end

  def test_should_return_type_casted_values_with_group_and_expression
    assert_equal 0.5, Account.group(:firm_name).sum("0.01 * credit_limit")["37signals"]
  end

  def test_should_group_by_summed_field_with_conditions
    c = Account.where("firm_id > 1").group(:firm_id).sum(:credit_limit)
    assert_nil        c[1]
    assert_equal 105, c[6]
    assert_equal 60,  c[2]
  end

  def test_should_group_by_summed_field_with_conditions_and_having
    relation = Account.where("firm_id > 1").group(:firm_id).having("sum(credit_limit) > 60")
    c = relation.sum(:credit_limit)
    assert_nil        c[1]
    assert_equal 105, c[6]
    assert_nil        c[2]

    assert_async_equal c, relation.async_sum(:credit_limit)
  end

  def test_should_group_by_fields_with_table_alias
    c = Account.group("accounts.firm_id").sum(:credit_limit)
    assert_equal 50,  c[1]
    assert_equal 105, c[6]
    assert_equal 60,  c[2]
  end

  def test_should_group_by_field_of_common_table_expression
    relation = Topic.with(read_topics: Topic.select("id AS topic_id", :last_read)).joins(:read_topics)

    assert_equal({ nil => 4, Date.new(2004, 4, 15) => 1 }, relation.group("read_topics.last_read").count)
    assert_equal({ [nil, true] => 4, [Date.new(2004, 4, 15), false] => 1 }, relation.group("read_topics.last_read", :approved).count)
  end if ActiveRecord::Base.lease_connection.supports_common_table_expressions?

  def test_should_calculate_grouped_with_longer_field
    field = "a" * Account.lease_connection.max_identifier_length

    Account.update_all("#{field} = credit_limit")

    c = Account.group(:firm_id).sum(field)
    assert_equal 50,  c[1]
    assert_equal 105, c[6]
    assert_equal 60,  c[2]
  end

  def test_should_calculate_with_invalid_field
    assert_equal 6, Account.calculate(:count, "*")
    assert_equal 6, Account.calculate(:count, :all)
  end

  def test_should_calculate_grouped_with_invalid_field
    c = Account.group("accounts.firm_id").count(:all)
    assert_equal 1, c[1]
    assert_equal 2, c[6]
    assert_equal 1, c[2]
  end

  def test_should_calculate_grouped_association_with_invalid_field
    c = Account.group(:firm).count(:all)
    assert_equal 1, c[companies(:first_firm)]
    assert_equal 2, c[companies(:rails_core)]
    assert_equal 1, c[companies(:first_client)]
  end

  def test_should_group_by_association_with_non_numeric_foreign_key
    Speedometer.create! id: "ABC"
    Minivan.create! id: "OMG", speedometer_id: "ABC"

    c = Minivan.group(:speedometer).count(:all)
    first_key = c.keys.first
    assert_equal Speedometer, first_key.class
    assert_equal 1, c[first_key]
  end

  def test_should_calculate_grouped_association_with_foreign_key_option
    Account.belongs_to :another_firm, class_name: "Firm", foreign_key: "firm_id"
    c = Account.group(:another_firm).count(:all)
    assert_equal 1, c[companies(:first_firm)]
    assert_equal 2, c[companies(:rails_core)]
    assert_equal 1, c[companies(:first_client)]
  end

  def test_should_calculate_grouped_association_with_primary_key_option
    firm = companies(:first_firm)
    clients = Client.where(id: [companies(:first_client).id, companies(:second_client).id])
    clients.update_all(firm_name: firm.name)

    assert_equal({ firm => 2 }, clients.group(:firm_with_primary_key).count)
  end

  def test_should_calculate_grouped_by_function
    c = Company.group("UPPER(#{ARTest::QUOTED_TYPE})").count(:all)
    assert_equal 2, c[nil]
    assert_equal 1, c["DEPENDENTFIRM"]
    assert_equal 5, c["CLIENT"]
    assert_equal 3, c["FIRM"]
  end

  def test_should_calculate_grouped_by_function_with_table_alias
    c = Company.group("UPPER(companies.#{ARTest::QUOTED_TYPE})").count(:all)
    assert_equal 2, c[nil]
    assert_equal 1, c["DEPENDENTFIRM"]
    assert_equal 5, c["CLIENT"]
    assert_equal 3, c["FIRM"]
  end

  def test_should_not_overshadow_enumerable_sum
    some_companies = companies(:rails_core).companies.order(:id)

    assert_equal 6, [1, 2, 3].sum(&:abs)
    assert_equal 15, some_companies.sum(&:id)
    assert_equal 25, some_companies.sum(10, &:id)
    assert_raises(TypeError) do
      some_companies.sum(&:name)
    end
    assert_equal "companies: LeetsoftJadedpixel", some_companies.sum("companies: ", &:name)
  end

  def test_sum_with_block_includes_new_records_of_an_association
    companies = companies(:rails_core).companies
    companies.build(name: "Unsaved")

    assert_equal 25, companies.sum { |company| company.name.size }
    assert_equal 3, companies.sum { 1 }
    assert_equal 8, companies.sum(5) { 1 }
  end

  def test_should_sum_scoped_field
    assert_equal 15, companies(:rails_core).companies.sum(:id)
  end

  def test_should_sum_scoped_field_with_from
    assert_equal Club.count, Organization.clubs.count
  end

  def test_should_sum_scoped_field_with_conditions
    assert_equal 8,  companies(:rails_core).companies.where("id > 7").sum(:id)
  end

  def test_should_group_by_scoped_field
    c = companies(:rails_core).companies.group(:name).sum(:id)
    assert_equal 7, c["Leetsoft"]
    assert_equal 8, c["Jadedpixel"]
  end

  def test_should_group_by_summed_field_through_association_and_having
    c = companies(:rails_core).companies.group(:name).having("sum(id) > 7").sum(:id)
    assert_nil      c["Leetsoft"]
    assert_equal 8, c["Jadedpixel"]
  end

  def test_should_count_selected_field_with_include
    assert_equal 6, Account.includes(:firm).distinct.count
    assert_equal 4, Account.includes(:firm).distinct.select(:credit_limit).count
    assert_equal 4, Account.includes(:firm).distinct.count("DISTINCT credit_limit")
    assert_equal 4, Account.includes(:firm).distinct.count("DISTINCT(credit_limit)")
  end

  def test_should_not_perform_joined_include_by_default
    assert_equal Account.count, Account.includes(:firm).count
    queries = capture_sql { Account.includes(:firm).count }
    assert_no_match(/join/i, queries.last)
  end

  def test_should_perform_joined_include_when_referencing_included_tables
    joined_count = Account.includes(:firm).where(companies: { name: "37signals" }).count
    assert_equal 1, joined_count
  end

  def test_should_count_scoped_select
    Account.update_all("credit_limit = NULL")
    assert_equal 0, Account.select("credit_limit").count
  end

  def test_should_count_scoped_select_with_options
    Account.update_all("credit_limit = NULL")
    Account.last.update_columns("credit_limit" => 49)
    Account.first.update_columns("credit_limit" => 51)

    assert_equal 1, Account.select("credit_limit").where("credit_limit >= 50").count
  end

  def test_should_count_manual_select_with_include
    assert_equal 6, Account.select("DISTINCT accounts.id").includes(:firm).count
  end

  def test_should_count_manual_select_with_count_all
    assert_equal 5, Account.select("DISTINCT accounts.firm_id").count(:all)
  end

  def test_should_count_with_manual_distinct_select_and_distinct
    assert_equal 4, Account.select("DISTINCT accounts.firm_id").distinct(true).count
  end

  def test_should_count_manual_select_with_group_with_count_all
    expected = { nil => 1, 1 => 1, 2 => 1, 6 => 2, 9 => 1 }
    actual = Account.select("DISTINCT accounts.firm_id").group("accounts.firm_id").count(:all)
    assert_equal expected, actual
  end

  def test_should_count_manual_with_count_all
    assert_equal 6, Account.count(:all)
  end

  def test_count_selected_arel_attribute
    assert_equal 5, Account.select(Account.arel_table[:firm_id]).count
    assert_equal 4, Account.distinct.select(Account.arel_table[:firm_id]).count
  end

  def test_count_selected_arel_attributes
    # Only MySQL supports COUNT with multiple columns, and only with DISTINCT.
    skip unless current_adapter?(:Mysql2Adapter, :TrilogyAdapter)

    assert_equal 5, Account.distinct.select(Account.arel_table[:id], Account.arel_table[:firm_id]).count
  end

  def test_count_with_column_parameter
    assert_equal 5, Account.count(:firm_id)
  end

  def test_count_with_arel_attribute
    assert_equal 5, Account.count(Account.arel_table[:firm_id])
  end

  def test_count_with_arel_star
    assert_equal 6, Account.count(Arel.star)
  end

  def test_count_with_distinct
    assert_equal 4, Account.select(:credit_limit).distinct.count
  end

  def test_count_with_aliased_attribute
    assert_equal 6, Account.count(:available_credit)
  end

  def test_count_with_column_and_options_parameter
    assert_equal 2, Account.where("credit_limit = 50 AND firm_id IS NOT NULL").count(:firm_id)
  end

  def test_should_count_field_in_joined_table
    assert_equal 5, Account.joins(:firm).count("companies.id")
    assert_equal 4, Account.joins(:firm).distinct.count("companies.id")
  end

  def test_count_arel_attribute_in_joined_table_with
    assert_equal 5, Account.joins(:firm).count(Company.arel_table[:id])
    assert_equal 4, Account.joins(:firm).distinct.count(Company.arel_table[:id])
  end

  def test_count_selected_arel_attribute_in_joined_table
    assert_equal 5, Account.joins(:firm).select(Company.arel_table[:id]).count
    assert_equal 4, Account.joins(:firm).distinct.select(Company.arel_table[:id]).count
  end

  def test_count_with_selected_field_in_joined_table_does_not_modify_receiver
    [
      Post.joins(:comments).select("comments.body"),
      Post.joins(:comments).distinct.select("comments.body"),
      Post.joins(:comments).includes(:comments).select("comments.body"),
      Post.includes(:comments).references(:comments).select("comments.body"),
    ].each do |posts|
      assert_no_changes -> { posts.references_values } do
        posts.count
        posts.count(:all)
      end
    end
  end

  def test_count_with_selected_field_in_joined_table_on_loaded_relation
    posts = Post.joins(:comments).select("comments.body").load
    assert_equal 12, posts.count
    assert_equal 12, posts.count(:all)

    posts = Post.joins(:comments).includes(:comments).select("comments.body").load
    assert_equal 5, posts.count
    assert_equal 5, posts.count(:all)
  end

  def test_count_with_selected_field_in_joined_table_by_association_name
    posts = Post.joins(:special_comments).select("special_comments.id")
    assert_equal 6, posts.count
    assert_equal 6, posts.distinct.count
    assert_empty posts.references_values
  end

  def test_should_count_field_in_joined_table_with_group_by
    c = Account.group("accounts.firm_id").joins(:firm).count("companies.id")

    [1, 6, 2, 9].each { |firm_id| assert_includes c.keys, firm_id }
  end

  def test_should_count_field_in_joined_table_with_group_by_when_tables_share_column_names
    assert Company.columns_hash.key?("status")
    assert Account.columns_hash.key?("status")

    counts = Company.joins(:account).group("accounts.status").count
    assert_equal({ "active" => 2, "trial" => 2, "suspended" => 1 }, counts)
  end

  def test_should_count_field_of_root_table_with_conflicting_group_by_column
    expected = { 1 => 2, 2 => 1, 4 => 5, 5 => 3, 7 => 1 }
    assert_equal expected, Post.joins(:comments).group(:post_id).count
    assert_equal expected, Post.joins(:comments).group("comments.post_id").count
    assert_equal expected, Post.joins(:comments).group(:post_id).select("DISTINCT posts.author_id").count(:all)
  end

  def test_count_with_no_parameters_isnt_deprecated
    assert_not_deprecated(ActiveRecord.deprecator) { Account.count }
  end

  def test_count_with_too_many_parameters_raises
    assert_raise(ArgumentError) { Account.count(1, 2, 3) }
  end

  def test_count_with_order
    assert_equal 6, Account.order(:credit_limit).count
  end

  def test_count_with_reverse_order
    assert_equal 6, Account.order(:credit_limit).reverse_order.count
  end

  def test_count_with_where_and_order
    assert_equal 1, Account.where(firm_name: "37signals").count
    assert_equal 1, Account.where(firm_name: "37signals").order(:firm_name).count
    assert_equal 1, Account.where(firm_name: "37signals").order(:firm_name).reverse_order.count
  end

  def test_count_with_block
    assert_equal 4, Account.count { |account| account.credit_limit.modulo(10).zero? }
  end

  def test_count_with_empty_in
    assert_queries_count(0) do
      assert_equal 0, Topic.where(id: []).count
      assert_async_equal 0, Topic.where(id: []).async_count
    end
  end

  def test_should_sum_expression
    assert_equal 636, Account.sum("2 * credit_limit")
  end

  def test_sum_expression_returns_zero_when_no_records_to_sum
    assert_equal 0, Account.where("1 = 2").sum("2 * credit_limit")
  end

  def test_count_with_from_option
    assert_equal Company.count(:all), Company.from("companies").count(:all)
    assert_equal Account.where("credit_limit = 50").count(:all),
        Account.from("accounts").where("credit_limit = 50").count(:all)
    assert_equal Company.where(type: "Firm").count(:type),
        Company.where(type: "Firm").from("companies").count(:type)
  end

  def test_sum_with_from_option
    assert_equal Account.sum(:credit_limit), Account.from("accounts").sum(:credit_limit)
    assert_equal Account.where("credit_limit > 50").sum(:credit_limit),
        Account.where("credit_limit > 50").from("accounts").sum(:credit_limit)
  end

  def test_average_with_from_option
    assert_equal Account.average(:credit_limit), Account.from("accounts").average(:credit_limit)
    assert_equal Account.where("credit_limit > 50").average(:credit_limit),
        Account.where("credit_limit > 50").from("accounts").average(:credit_limit)
  end

  def test_minimum_with_from_option
    assert_equal Account.minimum(:credit_limit), Account.from("accounts").minimum(:credit_limit)
    assert_equal Account.where("credit_limit > 50").minimum(:credit_limit),
        Account.where("credit_limit > 50").from("accounts").minimum(:credit_limit)
  end

  def test_maximum_with_from_option
    assert_equal Account.maximum(:credit_limit), Account.from("accounts").maximum(:credit_limit)
    assert_equal Account.where("credit_limit > 50").maximum(:credit_limit),
        Account.where("credit_limit > 50").from("accounts").maximum(:credit_limit)
  end

  def test_no_queries_for_empty_relation_on_count
    assert_queries_count(0) do
      assert_equal 0, Post.where(id: []).count
      assert_async_equal 0, Post.where(id: []).async_count
    end
  end

  def test_no_queries_for_empty_relation_on_sum
    assert_queries_count(0) do
      assert_equal 0, Post.where(id: []).sum(:tags_count)
      assert_async_equal 0, Post.where(id: []).async_sum(:tags_count)
    end
  end

  def test_no_queries_for_empty_relation_on_average
    assert_queries_count(0) do
      assert_nil Post.where(id: []).average(:tags_count)
      assert_async_equal nil, Post.where(id: []).async_average(:tags_count)
    end
  end

  def test_no_queries_for_empty_relation_on_minimum
    assert_queries_count(0) do
      assert_nil Account.where(id: []).minimum(:id)
      assert_async_equal nil, Account.where(id: []).async_minimum(:id)
    end
  end

  def test_no_queries_for_empty_relation_on_maximum
    assert_queries_count(0) do
      assert_nil Account.where(id: []).maximum(:id)
      assert_async_equal nil, Account.where(id: []).async_maximum(:id)
    end
  end

  def test_no_queries_for_empty_relation_on_grouped_count
    assert_no_queries do
      assert_equal({}, Post.where(id: []).group(:author_id).count)
      assert_async_equal({}, Post.where(id: []).group(:author_id).async_count)
    end
  end

  def test_no_queries_for_empty_relation_on_grouped_sum
    assert_no_queries do
      assert_equal({}, Post.where(id: []).group(:author_id).sum(:tags_count))
      assert_async_equal({}, Post.where(id: []).group(:author_id).async_sum(:tags_count))
    end
  end

  def test_maximum_with_not_auto_table_name_prefix_if_column_included
    Company.create!(name: "test", contracts: [Contract.new(developer_id: 7)])

    assert_equal 7, Company.includes(:contracts).maximum(:developer_id)
  end

  def test_minimum_with_not_auto_table_name_prefix_if_column_included
    Company.create!(name: "test", contracts: [Contract.new(developer_id: 7)])

    assert_equal 7, Company.includes(:contracts).minimum(:developer_id)
  end

  def test_sum_with_not_auto_table_name_prefix_if_column_included
    Company.create!(name: "test", contracts: [Contract.new(developer_id: 7)])

    assert_equal 7, Company.includes(:contracts).sum(:developer_id)
  end

  def test_sum_with_grouped_calculation
    expected = { 0 => 0, 1 => 0, 3 => 0 }

    assert_equal(expected, Post.group(:tags_count).sum)
  end

  def test_from_option_with_specified_index
    edges = Edge.from("edges /*! USE INDEX(unique_edge_index) */")
    assert_equal Edge.count(:all), edges.count(:all)
    assert_equal Edge.where("sink_id < 5").count(:all), edges.where("sink_id < 5").count(:all)
  end

  def test_from_option_with_table_different_than_class
    assert_equal Account.count(:all), Company.from("accounts").count(:all)
  end

  def test_distinct_is_honored_when_used_with_count_operation_after_group
    # Count the number of authors for approved topics
    approved_topics_count = Topic.group(:approved).count(:author_name)[true]
    assert_equal 4, approved_topics_count
    # Count the number of distinct authors for approved Topics
    distinct_authors_for_approved_count = Topic.group(:approved).distinct.count(:author_name)[true]
    assert_equal 3, distinct_authors_for_approved_count
  end

  def test_pluck
    assert_equal [1, 2, 3, 4, 5], Topic.order(:id).pluck(:id)
    assert_async_equal [1, 2, 3, 4, 5], Topic.order(:id).async_pluck(:id)
  end

  def test_async_pluck_on_loaded_relation
    relation = Topic.order(:id).load
    assert_async_equal relation.pluck(:id), relation.async_pluck(:id)
  end

  def test_async_pluck_none_relation
    assert_no_queries do
      assert_async_equal [], Topic.none.async_pluck(:id)
    end
  end

  def test_pluck_with_empty_in
    assert_queries_count(0) do
      assert_equal [], Topic.where(id: []).pluck(:id)
      assert_async_equal [], Topic.where(id: []).async_pluck(:id)
    end
  end

  def test_pluck_without_column_names
    assert_equal [[1, "Firm", 1, nil, "37signals", nil, 1, nil, "", "active"]], Company.order(:id).limit(1).pluck
  end

  def test_pluck_type_cast
    topic = topics(:first)
    relation = Topic.where(id: topic.id)
    assert_equal [ topic.approved ], relation.pluck(:approved)
    assert_equal [ topic.last_read ], relation.pluck(:last_read)
    assert_equal [ topic.written_on ], relation.pluck(:written_on)
    assert_equal(
      [[topic.written_on, topic.replies_count]],
      relation.pluck("min(written_on)", "min(replies_count)")
    )
  end

  def test_pluck_type_cast_with_conflict_column_names
    expected = [
      [Date.new(2004, 4, 15), "unread"],
      [Date.new(2004, 4, 15), "reading"],
      [Date.new(2004, 4, 15), "read"],
    ]
    actual = AuthorAddress.joins(author: [:topics, :books]).order(:"books.last_read")
      .where("books.last_read": [:unread, :reading, :read])
      .pluck(:"topics.last_read", :"books.last_read")

    assert_equal expected, actual
  end

  def test_pluck_type_cast_with_field_of_common_table_expression
    topic = topics(:first)
    relation = Topic.with(read_topics: Topic.select("id AS topic_id", :last_read)).joins(:read_topics).where(id: topic.id)

    assert_equal [Date.new(2004, 4, 15)], relation.pluck("read_topics.last_read")
    assert_equal Date.new(2004, 4, 15), relation.pick("read_topics.last_read")
  end if ActiveRecord::Base.lease_connection.supports_common_table_expressions?

  def test_pluck_type_cast_with_joins_without_table_name_qualified_column
    assert_pluck_type_cast_without_table_name_qualified_column(AuthorAddress.joins(author: :books))
  end

  def test_pluck_type_cast_with_left_joins_without_table_name_qualified_column
    assert_pluck_type_cast_without_table_name_qualified_column(AuthorAddress.left_joins(author: :books))
  end

  def test_pluck_type_cast_with_eager_load_without_table_name_qualified_column
    assert_pluck_type_cast_without_table_name_qualified_column(AuthorAddress.eager_load(author: :books))
  end

  def assert_pluck_type_cast_without_table_name_qualified_column(author_addresses)
    expected = [
      [nil, "unread"],
      ["ebook", "reading"],
      ["paperback", "read"],
    ]
    actual = author_addresses.order(:last_read)
      .where("books.last_read": [:unread, :reading, :read])
      .pluck(:format, :last_read)

    assert_equal expected, actual
  end
  private :assert_pluck_type_cast_without_table_name_qualified_column

  def test_pluck_with_type_cast_does_not_corrupt_the_query_cache
    topic = topics(:first)
    relation = Topic.where(id: topic.id)
    assert_queries_count 1 do
      Topic.cache do
        kind = relation.select(:written_on).load.first.read_attribute_before_type_cast(:written_on).class
        relation.pluck(:written_on)
        assert_kind_of kind, relation.select(:written_on).load.first.read_attribute_before_type_cast(:written_on)
      end
    end
  end

  def test_pluck_and_distinct
    assert_equal [50, 53, 55, 60], Account.order(:credit_limit).distinct.pluck(:credit_limit)
  end

  if ActiveRecord::Base.lease_connection.supports_window_functions?
    def test_distinct_pluck_ordered_by_a_column_it_does_not_select
      Post.delete_all
      [["a", 5], ["c", 3], ["b", 1], ["a", 2], ["b", 7], ["c", 9]].each do |title, position|
        Post.create!(title: title, body: "body", legacy_comments_count: position)
      end
      posts = Post.distinct.order(:legacy_comments_count)

      assert_equal ["b", "a", "c"], posts.pluck(:title)
      assert_equal ["b"], posts.limit(1).pluck(:title)
      assert_equal ["a", "c"], posts.offset(1).limit(2).pluck(:title)
      assert_equal "b", posts.pick(:title)
      assert_equal ["c", "b", "a"], posts.reverse_order.pluck(:title)
      assert_equal [["b", "body"], ["a", "body"]], posts.limit(2).pluck(:title, :body)
      assert_equal ["c", "b", "a"], posts.reorder(:body, legacy_comments_count: :desc).pluck(:title)
    end

    def test_distinct_select_ordered_by_a_column_it_does_not_select
      Post.delete_all
      [["a", 5], ["c", 3], ["b", 1], ["a", 2], ["b", 7], ["c", 9]].each do |title, position|
        Post.create!(title: title, body: "body", legacy_comments_count: position)
      end
      posts = Post.distinct.order(:legacy_comments_count).select(:title)

      assert_equal ["b", "a", "c"], posts.map(&:title)
      assert_equal ["b", "a"], posts.limit(2).map(&:title)
      assert_equal ["a", "c"], posts.offset(1).limit(2).map(&:title)
      assert_equal "b", posts.first.title
      assert_equal "c", posts.last.title
      assert_equal 2, posts.limit(2).count
      assert_equal 2, posts.limit(2).count(:title)
      assert_predicate posts.limit(2), :exists?
    end

    def test_subquery_of_distinct_values_ordered_by_a_column_it_does_not_select
      Post.delete_all
      [["a", 5], ["c", 3], ["b", 1], ["a", 2], ["b", 7], ["c", 9]].each do |title, position|
        Post.create!(title: title, body: "body", legacy_comments_count: position)
      end
      posts = Post.distinct.order(:legacy_comments_count).select(:title)

      assert_equal ["a", "a", "b", "b"], Post.where(title: posts.limit(2)).pluck(:title).sort
      assert_equal ["c", "c"], Post.where.not(title: posts.limit(2)).pluck(:title)
      assert_equal ["a", "b"], Post.from(posts.limit(2), :posts).pluck(:title).sort
    end

    def test_distinct_pluck_ordered_by_a_column_of_a_joined_table
      posts = Post.joins(:comments).distinct.order("comments.id" => :desc)
      expected = Post.joins(:comments).order("comments.id" => :desc).pluck(:title).uniq

      assert_equal expected, posts.pluck(:title)
      assert_equal expected.first(2), posts.limit(2).pluck(:title)
    end
  end

  def test_distinct_pluck_ordered_by_selected_columns_does_not_number_the_rows
    assert_queries_match(/SELECT DISTINCT/, count: 1) do
      Post.distinct.order(:title, :id).limit(1).pluck(:id, :title)
    end
  end

  def test_pluck_in_relation
    company = Company.first
    contract = company.contracts.create!
    assert_equal [contract.id], company.contracts.pluck(:id)
  end

  def test_pluck_on_aliased_attribute
    assert_equal "The First Topic", Topic.order(:id).pluck(:heading).first
  end

  def test_pluck_with_serialization
    t = Topic.create!(content: { "foo" => "bar" })
    assert_equal [{ "foo" => "bar" }], Topic.where(id: t.id).pluck(:content)
  end

  def test_pluck_with_qualified_column_name
    assert_equal [1, 2, 3, 4, 5], Topic.order(:id).pluck("topics.id")
  end

  def test_pluck_auto_table_name_prefix
    c = Company.create!(name: "test", contracts: [Contract.new])
    assert_equal [c.id], Company.joins(:contracts).pluck(:id)
  end

  def test_pluck_if_table_included
    c = Company.create!(name: "test", contracts: [Contract.new(developer_id: 7)])
    assert_equal [c.id], Company.includes(:contracts).where("contracts.id" => c.contracts.first).pluck(:id)
  end

  def test_pluck_not_auto_table_name_prefix_if_column_joined
    company = Company.create!(name: "test", contracts: [Contract.new(developer_id: 7)])
    metadata = company.contracts.first.metadata
    assert_equal [metadata], Company.joins(:contracts).pluck(:metadata)
  end

  def test_pluck_with_selection_clause
    assert_equal [50, 53, 55, 60], Account.pluck(Arel.sql("DISTINCT credit_limit")).sort
    assert_equal [50, 53, 55, 60], Account.pluck(Arel.sql("DISTINCT accounts.credit_limit")).sort
    assert_equal [50, 53, 55, 60], Account.pluck(Arel.sql("DISTINCT(credit_limit)")).sort
    assert_equal [50 + 53 + 55 + 60], Account.pluck(Arel.sql("SUM(DISTINCT(credit_limit))"))
  end

  def test_pluck_with_hash_argument
    expected = [
      [1, "The First Topic"],
      [2, "The Second Topic of the day"],
      [3, "The Third Topic of the day"]
    ]
    assert_equal expected, Topic.order(:id).limit(3).pluck(:id, topics: :title)
    assert_equal expected, Topic.order(:id).limit(3).pluck("id", "topics" => "title")
    assert_equal expected, Topic.order(:id).limit(3).pluck(:id, topics: [:title])
    assert_equal expected, Topic.order(:id).limit(3).pluck("id", "topics" => ["title"])
  end

  def test_pluck_with_hash_argument_with_multiple_tables
    expected = [
      [1, 1, "Thank you for the welcome"],
      [1, 2, "Thank you again for the welcome"],
      [2, 3, "Don't think too hard"]
    ]
    assert_equal expected, Post.joins(:comments).order(posts: { id: :asc }, comments: { id: :asc }).limit(3).pluck(:id, comments: [:id, :body])
    assert_equal expected, Post.joins(:comments).order(posts: { id: :asc }, comments: { id: :asc }).limit(3).pluck(posts: :id, comments: [:id, :body])
    assert_equal expected, Post.joins(:comments).order(posts: { id: :asc }, comments: { id: :asc }).limit(3).pluck(posts: [:id], comments: [:id, :body])
  end

  def test_pluck_with_hash_argument_containing_non_existent_field
    assert_raises(ActiveRecord::StatementInvalid) do
      Topic.pluck(topics: [:non_existent])
    end
  end

  def test_ids
    assert_equal Company.all.map(&:id).sort, Company.all.ids.sort
  end

  def test_ids_for_a_composite_primary_key
    assert_equal Cpk::Book.all.map(&:id).sort, Cpk::Book.all.ids.sort
  end

  def test_pluck_for_a_composite_primary_key
    assert_equal Cpk::Book.all.pluck([:author_id, :id]).sort, Cpk::Book.all.ids.sort
  end

  def test_ids_for_a_composite_primary_key_with_scope
    book = cpk_books(:cpk_great_author_first_book)

    assert_equal [book.id], Cpk::Book.all.where(title: book.title).ids
  end

  def test_ids_for_a_composite_primary_key_on_loaded_relation
    book = cpk_books(:cpk_great_author_first_book)
    relation = Cpk::Book.where(title: book.title)
    relation.to_a

    assert_predicate relation, :loaded?
    assert_equal [book.id], relation.ids
  end

  def test_ids_with_a_primary_key_that_pluck_refuses
    weird_class = Class.new(ActiveRecord::Base) do
      self.table_name = "weirds"
      self.primary_key = "a$b"
      has_many :children, anonymous_class: self, foreign_key: "from"
    end
    weird_class.create!("a$b" => "parent")
    2.times { |i| weird_class.create!("a$b" => "child#{i}", "from" => "parent") }
    weirds = weird_class.where("from" => nil)
    parents = weirds.eager_load(:children)

    assert_raises(ActiveRecord::UnknownAttributeReference) { weirds.pluck("a$b") }
    assert_equal ["parent"], weirds.ids
    assert_async_equal ["parent"], weirds.async_ids
    assert_equal ["parent"], weirds.all.load.ids
    assert_equal ["parent"], weird_class.from(weirds, :parents).ids
    assert_equal ["parent"], parents.ids
    assert_equal ["parent"], parents.where.not(children: { id: nil }).ids
    assert_equal ["parent"], parents.order("children.id").ids

    weird_class.primary_key = ["from", "a$b"]
    assert_equal [["parent", "child0"], ["parent", "child1"]], weird_class.where("from" => "parent").ids.sort
  end

  def test_ids_with_scope
    scoped_ids = [1, 2]
    assert_equal Company.where(id: scoped_ids).map(&:id).sort, Company.where(id: scoped_ids).ids.sort
  end

  def test_ids_on_relation
    company = Company.first
    contract = company.contracts.create!
    assert_equal [contract.id], company.contracts.ids
  end

  def test_ids_on_loaded_relation
    loaded_companies = Company.all.load
    company_ids = Company.all.map(&:id)
    assert_queries_count(0) do
      assert_equal company_ids.sort, loaded_companies.ids.sort
    end
  end

  def test_ids_on_loaded_relation_with_scope
    scoped_ids = [1, 2]
    loaded_companies = Company.where(id: scoped_ids).load
    company_ids = Company.where(id: scoped_ids).map(&:id)
    assert_queries_count(0) do
      assert_equal company_ids.sort, loaded_companies.ids.sort
    end
  end

  def test_ids_async_on_loaded_relation
    loaded_companies = Company.all.order(:id).load
    assert_async_equal loaded_companies.ids, loaded_companies.async_ids
  end

  def test_ids_with_contradicting_scope
    empty_scope_ids = []
    company_ids = Company.where(id: empty_scope_ids).map(&:id)
    assert_predicate company_ids, :empty?
    assert_queries_count(0) do
      assert_equal company_ids, Company.where(id: empty_scope_ids).ids
      assert_async_equal company_ids, Company.where(id: empty_scope_ids).async_ids
    end
  end

  def test_ids_with_join
    company = Company.first
    company.contracts.create!
    assert_equal [company.id], Company.joins(:contracts).where("contracts.id" => company.contracts.first).ids
  end

  def test_ids_with_polymorphic_relation_join
    part = ShipPart.create!(name: "has trinket")
    part.trinkets.create!

    assert_equal [part.id], ShipPart.joins(:trinkets).ids
    assert_async_equal [part.id], ShipPart.joins(:trinkets).async_ids
  end

  def test_ids_with_eager_load
    company = Company.first
    5.times { company.contracts.create! }
    assert_equal Company.all.map(&:id).sort, Company.all.eager_load(:contracts).ids.sort
  end

  def test_ids_with_eager_load_leaves_out_unreferenced_joins
    posts = Post.eager_load(:comments)

    [
      [posts, Post.all],
      [posts.where(author_id: 1), Post.where(author_id: 1)],
      [posts.order(title: :desc, id: :asc).limit(3).offset(1), Post.order(title: :desc, id: :asc).limit(3).offset(1)],
      [posts.distinct.order(:title, :id), Post.order(:title, :id)],
      [Post.eager_load(:author).left_joins(:comments), Post.all],
    ].each do |relation, expected|
      ids = nil
      queries = capture_sql { ids = relation.ids }

      assert_no_match(/JOIN|DISTINCT|GROUP BY/, queries.first)
      if relation.order_values.any?
        assert_equal expected.map(&:id), ids
      else
        assert_equal expected.map(&:id).sort, ids.sort
      end
    end
  end

  def test_ids_with_eager_load_keeps_joins_that_can_change_the_records
    posts = Post.eager_load(:comments)

    [
      posts.where(comments: { id: nil }),
      posts.where("comments.id > 0"),
      posts.joins(:author),
      posts.from(Post.where("id > 1"), :posts),
    ].each do |relation|
      ids = nil
      queries = capture_sql { ids = relation.ids }

      assert_match(/JOIN/, queries.first)
      assert_equal relation.map(&:id).sort, ids.sort
    end
  end

  def test_ids_with_eager_load_returns_the_ids_in_the_order_of_the_records
    posts = Post.eager_load(:comments).where.not(comments: { id: nil })

    [
      posts.order("comments.id DESC"),
      posts.order(comments: { id: :desc }),
      posts.order("posts.author_id", "comments.id DESC"),
      posts.order(Arel.sql("comments.id + 1")).reverse_order,
      posts.order("comments.id DESC").limit(2),
      posts.order("comments.id DESC").limit(2).offset(1),
      posts.distinct.order("comments.id DESC"),
      posts.from(Post.where("id > 1"), :posts).order(:title, :id),
    ].each do |relation|
      expected = relation.map(&:id)

      assert_equal expected, relation.spawn.ids
      assert_async_equal expected, relation.spawn.async_ids
    end
  end

  def test_ids_with_eager_load_and_an_aggregate_in_the_order
    posts = Post.eager_load(:comments).where.not(comments: { id: nil })
    max_ids = Comment.group(:post_id).maximum(:id)
    counts = Comment.group(:post_id).count
    by_max_id = max_ids.keys.sort_by { |id| -max_ids[id] }

    [
      posts.order(Arel.sql("MAX(comments.id) DESC")),
      posts.order(Comment.arel_table[:id].maximum.desc),
      posts.order(Arel.sql("COALESCE(MAX(comments.id), 0) DESC")),
      posts.from(Post.all, :posts).order(Arel.sql("MAX(comments.id) DESC")),
    ].each do |relation|
      assert_equal by_max_id, relation.ids
    end

    assert_equal by_max_id.first(2), posts.order(Arel.sql("MAX(comments.id) DESC")).limit(2).ids
    assert_equal counts.keys.sort_by { |id| [-counts[id], id] }, posts.order(Arel.sql("COUNT(comments.id) DESC"), :id).ids
  end

  def test_ids_with_eager_load_and_having
    posts = Post.eager_load(:comments).having("COUNT(comments.id) > 1")
    max_ids = Comment.group(:post_id).having("COUNT(*) > 1").maximum(:id)

    assert_equal max_ids.keys.sort_by { |id| -max_ids[id] }, posts.order(Arel.sql("MAX(comments.id) DESC")).ids

    if current_adapter?(:SQLite3Adapter)
      assert_equal max_ids.keys.sort, posts.order("comments.id DESC").ids.sort
    end
  end

  def test_distinct_pluck_with_eager_load_and_group_leaves_out_unreferenced_joins
    posts = Post.eager_load(:comments).distinct.group(:author_id).order(:author_id)

    queries = capture_sql do
      assert_equal Post.distinct.order(:author_id).pluck(:author_id), posts.pluck(:author_id)
    end
    assert_no_match(/JOIN/, queries.last)

    assert_equal Post.joins(:comments).distinct.pluck("comments.id").sort,
      Post.eager_load(:comments).distinct.group("comments.id").pluck("comments.id").compact.sort
  end

  def test_count_with_eager_load_leaves_out_unreferenced_joins
    posts = Post.eager_load(:comments)

    [
      [posts, Post.count],
      [posts.distinct, Post.count],
      [posts.select(:author_id), Post.count],
      [posts.where(author_id: 1), Post.where(author_id: 1).count],
      [posts.limit(3), 3],
      [posts.order(:title).offset(2), Post.count - 2],
      [posts.order("comments.id").limit(3), 3],
      [Post.eager_load(:author).left_joins(:comments), Post.count],
    ].each do |relation, expected|
      [-> { relation.count }, -> { relation.count(:id) }, -> { relation.size }].each do |count|
        queries = capture_sql { assert_equal expected, count.call }

        assert_equal 1, queries.size
        assert_no_match(/JOIN|DISTINCT/, queries.first)
      end
    end
  end

  def test_count_of_own_column_with_eager_load_leaves_out_unreferenced_joins
    posts = Post.eager_load(:comments)
    author_ids = Post.all.map(&:author_id).uniq

    [
      -> { posts.count(:author_id) },
      -> { posts.count("posts.author_id") },
      -> { posts.distinct.count(:author_id) },
      -> { posts.select(:author_id).distinct.count },
    ].each do |count|
      queries = capture_sql { assert_equal author_ids.size, count.call }

      assert_match(/DISTINCT/, queries.first)
      assert_no_match(/JOIN/, queries.first)
    end
  end

  def test_count_with_eager_load_keeps_joins_that_can_change_the_count
    posts = Post.eager_load(:comments)
    records = posts.to_a
    commented = records.select { |post| post.comments.any? }

    [
      [-> { posts.where("comments.id > 0").count }, commented.size],
      [-> { posts.where("comments.id > 0").size }, commented.size],
      [-> { posts.where("comments.id > 0").count(:author_id) }, commented.map(&:author_id).uniq.size],
      [-> { posts.count("comments.id") }, commented.sum { |post| post.comments.size }],
      [-> { posts.joins(:author).count }, records.count(&:author)],
    ].each do |count, expected|
      queries = capture_sql { assert_equal expected, count.call }

      assert_match(/JOIN/, queries.first)
    end
  end

  def test_eager_load_with_joins_of_a_has_one_that_matches_several_rows_uses_each_record_once
    2.times { |i| VerySpecialComment.create!(post: posts(:welcome), body: "Comment #{i}") }
    relation = Post.eager_load(:author).joins(:very_special_comment).order(:id)
    ids = relation.map(&:id)

    assert_equal ids.uniq, ids
    assert_equal ids.size, relation.count
    assert_equal ids, relation.ids
    assert_equal ids, relation.reorder(nil).in_batches(of: 1).flat_map(&:ids)
  end

  def test_eager_load_with_a_scope_that_joins_on_the_owners_table_keeps_the_joins
    post_class = Class.new(ActiveRecord::Base) do
      self.table_name = "posts"
      self.inheritance_column = nil
      def self.name; "Post"; end
      # The join can't be nested in the one of the comments, so it leaves posts out.
      has_many :comments_of_david, -> { joins("INNER JOIN authors ON authors.id = posts.author_id").where("authors.name = 'David'") },
        class_name: "Comment", foreign_key: :post_id
    end
    relation = post_class.eager_load(:comments_of_david).order(:id)
    ids = relation.map(&:id)

    assert_equal Post.where(author_id: authors(:david).id).order(:id).ids, ids
    assert_equal ids.size, relation.count
    assert_equal ids, relation.ids
    assert_equal ids.each_slice(2).to_a, relation.reorder(nil).in_batches(of: 2).map { |batch| batch.ids.sort }
    assert_not relation.where(author_id: authors(:mary).id).exists?
    assert_equal ids.size, relation.reorder(nil).update_all(title: "Updated")
  end

  def test_many_with_eager_load_counts_records_in_one_query
    posts = Post.eager_load(:comments)

    queries = capture_sql do
      assert_predicate posts, :many?
      assert_not_predicate posts.where(id: 1), :many?
      assert_predicate posts.where(id: 1), :one?
    end

    assert_equal 3, queries.size
    assert_no_match(/JOIN/, queries.join)
  end

  def test_ids_with_preload
    company = Company.first
    5.times { company.contracts.create! }
    assert_equal Company.all.map(&:id).sort, Company.all.preload(:contracts).ids.sort
  end

  def test_ids_with_includes
    company = Company.first
    5.times { company.contracts.create! }
    assert_equal Company.all.map(&:id).sort, Company.all.includes(:contracts).ids.sort
  end

  def test_ids_with_includes_and_non_primary_key_order
    rating = 1
    Company.all.each { |company| company.update!(rating: rating += 1) }
    assert_equal Company.all.sort_by(&:rating).map(&:id), Company.includes(:comments).order(:rating).ids
  end

  def test_ids_with_includes_and_scope
    scoped_ids = [1, 2]
    company = Company.where(id: scoped_ids).first
    5.times { company.contracts.create! }
    assert_equal Company.where(id: scoped_ids).map(&:id).sort, Company.includes(:contracts).where(id: scoped_ids).ids.sort
  end

  def test_ids_with_includes_and_table_scope
    company = Company.first
    company.contracts.create!
    assert_equal [company.id], Company.includes(:contracts).where("contracts.id" => company.contracts.first).ids
  end

  def test_ids_on_loaded_relation_with_includes_and_table_scope
    company = Company.first
    company.contracts.create!
    loaded_companies = Company.includes(:contracts).where("contracts.id" => company.contracts.first).load
    assert_queries_count(0) do
      assert_equal [company.id], loaded_companies.ids
    end
  end

  def test_ids_with_includes_limit_and_empty_result
    assert_equal [], Topic.includes(:replies).limit(0).ids
    assert_equal [], Topic.includes(:replies).limit(1).where("0 = 1").ids
  end

  def test_ids_with_includes_joins_limit_and_empty_table
    Post.delete_all
    Comment.delete_all

    assert_equal [], Post.includes(:comments).joins(:comments).limit(1).ids
  end

  def test_ids_with_includes_offset
    assert_equal [5], Topic.includes(:replies).order(:id).offset(4).ids
    assert_equal [], Topic.includes(:replies).order(:id).offset(5).ids
  end

  def test_pluck_with_includes_limit_and_empty_result
    assert_equal [], Topic.includes(:replies).limit(0).pluck(:id)
    assert_equal [], Topic.includes(:replies).limit(1).where("0 = 1").pluck(:id)
  end

  def test_pluck_with_includes_joins_limit_and_empty_table
    Post.delete_all
    Comment.delete_all

    assert_equal [], Post.includes(:comments).joins(:comments).limit(1).pluck(:id)
  end

  def test_pluck_aggregation_with_includes_joins_limit_and_empty_table
    Post.delete_all
    Comment.delete_all

    assert_equal [[nil, 0]], Post.includes(:comments).joins(:comments).limit(1).pluck(Arel.sql("MAX(posts.id), COUNT(*)"))
  end

  def test_pluck_with_includes_offset
    assert_equal [5], Topic.includes(:replies).order(:id).offset(4).pluck(:id)
    assert_equal [], Topic.includes(:replies).order(:id).offset(5).pluck(:id)
  end

  def test_pluck_with_includes_limit_and_offset_counts_records_not_joined_rows
    relation = Post.includes(:comments).order(:id)

    assert_equal Post.order(:id).limit(3).ids, relation.limit(3).pluck(:id).uniq
    assert_equal Post.order(:id).offset(1).limit(3).ids, relation.offset(1).limit(3).pluck(:id).uniq
  end

  def test_pluck_aggregation_with_includes_and_limit
    relation = Post.includes(:comments)

    assert_equal relation.pluck(Arel.sql("COUNT(*)")), relation.limit(1).pluck(Arel.sql("COUNT(*)"))
  end

  def test_maximum_and_minimum_with_eager_load_leave_out_unreferenced_joins
    ids = Post.where(author_id: 1).ids

    [Post.eager_load(:comments), Post.includes(:comments)].each do |posts|
      posts = posts.where(author_id: 1).order("comments.id")

      assert_queries_match(/\A((?!JOIN).)*\z/, count: 2) do
        assert_equal ids.max, posts.maximum(:id)
        assert_equal ids.min, posts.minimum(:id)
      end
    end
  end

  def test_maximum_and_minimum_with_eager_load_and_limit
    ids = Post.order(:id).ids
    posts = Post.eager_load(:comments).order(:id).limit(3).offset(1)

    assert_equal ids[3], posts.maximum(:id)
    assert_equal ids[1], posts.minimum(:id)
  end

  def test_maximum_with_eager_load_keeps_joins_that_the_query_refers_to
    posts = Post.eager_load(:comments)

    assert_queries_match(/JOIN/, count: 3) do
      assert_equal Comment.maximum(:id), posts.maximum("comments.id")
      assert_equal Comment.maximum(:post_id), posts.where("comments.id > 0").maximum(:id)
      assert_equal Comment.maximum(:post_id), Post.eager_load(:author).joins(:comments).maximum(:id)
    end
  end

  def test_distinct_sum_and_average_with_eager_load_leave_out_unreferenced_joins
    posts = Post.eager_load(:comments).distinct

    queries = capture_sql do
      assert_equal Post.distinct.sum(:author_id), posts.sum(:author_id)
      assert_equal Post.distinct.average(:author_id), posts.average(:author_id)
    end

    assert_equal 4, queries.size
    queries.each { |sql| assert_no_match(/JOIN/, sql) }
  end

  def test_sum_with_eager_load_adds_a_value_for_each_joined_row
    posts = Post.eager_load(:comments)

    assert_equal posts.pluck(:id).sum, posts.sum(:id)
    assert_not_equal Post.sum(:id), posts.sum(:id)
  end

  def test_grouped_calculations_with_eager_load_leave_out_unreferenced_joins
    posts = Post.group(:author_id)
    eager_loaded = posts.eager_load(:comments)

    queries = capture_sql do
      assert_equal posts.count, eager_loaded.count
      assert_equal posts.distinct.count(:type), eager_loaded.distinct.count(:type)
      assert_equal posts.maximum(:id), eager_loaded.maximum(:id)
      assert_equal posts.minimum(:id), eager_loaded.minimum(:id)
      assert_equal posts.distinct.sum(:id), eager_loaded.distinct.sum(:id)
      assert_equal posts.order(:author_id).limit(1).count, eager_loaded.order(:author_id).limit(1).count
    end

    assert_equal 12, queries.size
    queries.each { |sql| assert_no_match(/JOIN/, sql) }
  end

  def test_grouped_calculations_with_eager_load_keep_joins_that_the_query_refers_to
    posts = Post.eager_load(:comments)

    assert_equal Comment.group(:type).maximum(:post_id), posts.where.not(comments: { id: nil }).group("comments.type").maximum(:id)
    assert_equal Comment.group(:post_id).having("COUNT(*) > 1").count.keys.sort,
      posts.group(:id).having("COUNT(comments.id) > 1").maximum(:id).keys.sort
  end

  def test_grouped_count_with_eager_load_and_having_counts_the_records_of_each_group
    [
      Post.group(:author_id).having("MAX(posts.id) > 5"),
      Post.group(:author_id).having("posts.author_id > 0"),
      Post.group(:author_id).having(author_id: 1),
      Post.group(:author_id, :type).having("COUNT(DISTINCT posts.id) > 1"),
      Post.group(:author).having("MAX(posts.id) > 5"),
      Post.group(:author_id).having("MAX(posts.id) > 1").order(Arel.sql("MAX(posts.id) DESC")).limit(2).offset(1),
    ].each do |posts|
      expected = posts.count
      assert_not_empty expected

      [:author, :comments].each do |association|
        eager_loaded = posts.eager_load(association)

        assert_equal expected, eager_loaded.count
        assert_equal expected, eager_loaded.count(:all)
        assert_equal expected, eager_loaded.count(:id)
        assert_equal expected, eager_loaded.distinct.count
        assert_equal posts.distinct.count(:type), eager_loaded.count(:type)
      end
    end
  end

  def test_grouped_count_with_eager_load_and_having_on_a_joined_table
    posts = Post.eager_load(:comments)
    joined = Post.left_joins(:comments).distinct

    [
      -> relation { relation.group(:author_id).having("COUNT(comments.id) > 1") },
      -> relation { relation.group("comments.type").having(comments: { type: "SpecialComment" }) },
      -> relation { relation.group(:author_id).having("COUNT(comments.id) > 0").order(Arel.sql("MAX(comments.id) DESC")).limit(1) },
    ].each do |build|
      expected = build.call(joined).count
      assert_not_empty expected

      assert_equal expected, build.call(posts).count
      assert_equal expected, build.call(posts).count(:all)
    end
  end

  if current_adapter?(:Mysql2Adapter, :TrilogyAdapter)
    def test_grouped_count_with_having_on_a_selected_primary_key
      connection = ActiveRecord::Base.lease_connection
      old_sql_mode = connection.select_value("SELECT @@SESSION.sql_mode")
      # Otherwise, a column that isn't in the GROUP BY can't be selected.
      connection.execute("SET SESSION sql_mode = #{connection.quote(old_sql_mode.sub("ONLY_FULL_GROUP_BY", ""))}")

      posts = Post.where(id: 6..).group(:author_id)
      expected = posts.count
      assert_not_empty expected

      ["id", :id, "posts.id"].each do |column|
        assert_equal expected, posts.select(column).having("id > 5").count
      end
    ensure
      connection.execute("SET SESSION sql_mode = #{connection.quote(old_sql_mode)}")
    end
  end

  def test_distinct_pluck_with_eager_load_leaves_out_unreferenced_joins
    posts = Post.eager_load(:comments).distinct
    author_ids = Post.all.map(&:author_id).uniq.sort

    [
      [posts, [:author_id], author_ids],
      [posts, ["posts.author_id"], author_ids],
      [posts, [{ posts: :author_id }], author_ids],
      [posts.order(:author_id), [:author_id], author_ids],
      [posts.where(author_id: 1), [:author_id, :id], Post.where(author_id: 1).map { |post| [post.author_id, post.id] }.sort],
      [Post.eager_load(:author).distinct.order(:author_id).limit(2), [:author_id], author_ids.first(2)],
    ].each do |relation, columns, expected|
      values = nil
      queries = capture_sql { values = relation.pluck(*columns) }

      assert_match(/SELECT DISTINCT/, queries.first)
      assert_no_match(/JOIN/, queries.first)
      assert_equal expected, values.sort
    end
  end

  def test_distinct_pluck_with_eager_load_keeps_joins_that_can_change_the_values
    posts = Post.eager_load(:comments).distinct
    records = Post.eager_load(:comments).to_a
    commented = records.select { |post| post.comments.any? }

    [
      [posts.where("comments.id > 0"), [:author_id], commented.map(&:author_id).uniq],
      [posts.where("comments.id > 0"), ["comments.post_id"], commented.map(&:id)],
      [posts.where("comments.id > 0"), [:author_id, { comments: :post_id }], commented.map { |post| [post.author_id, post.id] }],
      [posts.joins(:author), [:author_id], records.select(&:author).map(&:author_id).uniq],
    ].each do |relation, columns, expected|
      values = nil
      queries = capture_sql { values = relation.pluck(*columns) }

      assert_match(/JOIN/, queries.first)
      assert_equal expected.sort, values.sort
    end
  end

  def test_pluck_with_eager_load_returns_a_value_for_each_joined_row
    rows = Post.eager_load(:comments).sum { |post| [post.comments.size, 1].max }

    assert_equal rows, Post.eager_load(:comments).pluck(:id).size
  end

  def test_pluck_with_join
    assert_equal [[2, 2], [4, 4]], Reply.includes(:topic).order(:id).pluck(:id, topics: [:id])
    assert_equal [[2, 2], [4, 4]], Reply.includes(:topic).order(:id).pluck(:id, topics: :id)
    assert_equal [[2, 2], [4, 4]], Reply.includes(:topic).order(:id).pluck(:id, :"topics.id")
  end

  def test_pluck_with_join_alias
    assert_equal [[2, 1], [4, 3]], Reply.includes(:topic).order(:id).pluck(:id, topic: [:id])
    assert_equal [[2, 1], [4, 3]], Reply.includes(:topic).order(:id).pluck(:id, topic: :id)
    assert_equal [[2, 1], [4, 3]], Reply.includes(:topic).order(:id).pluck(:id, :"topic.id")
  end

  def test_calculate_with_includes_joins_limit_and_empty_table
    Post.delete_all
    Comment.delete_all

    assert_equal 0, Post.includes(:comments).joins(:comments).limit(1).count
    assert_nil Post.includes(:comments).joins(:comments).limit(1).maximum(:id)
  end

  def test_calculate_with_includes_and_limit_counts_records_not_joined_rows
    post_ids = Post.order(:id).limit(2).ids

    assert_equal Comment.where(post_id: post_ids).maximum(:id),
      Post.includes(:comments).order(:id).limit(2).maximum("comments.id")
  end

  def test_count_of_a_column_with_eager_load_and_limit_counts_values_of_the_ordered_records
    posts = Post.eager_load(:author)

    [
      posts.order(id: :desc).limit(3),
      posts.order(:id).limit(2),
      posts.order(:id).offset(2).limit(3),
      posts.order(:id).offset(5),
      posts.order(:id).reverse_order.limit(3),
      posts.order("posts.id DESC").limit(3),
      posts.order(Arel.sql("ABS(posts.id - 100)")).limit(3),
      posts.order("authors.name", :id).limit(3),
      posts.joins(:author).order(id: :desc).limit(3),
      Post.includes(:author).references(:author).order(id: :desc).limit(3),
      Post.includes(:author).order(id: :desc).limit(3),
    ].each do |relation|
      expected = relation.to_a.map(&:author_id).uniq.size

      assert_queries_count(1) do
        assert_equal expected, relation.count(:author_id), relation.to_sql
      end
      assert_equal relation.to_a.filter_map { |post| post.author&.name }.uniq.size, relation.count("authors.name"), relation.to_sql
    end
  end

  def test_group_by_with_order_by_virtual_count_attribute
    expected = { "SpecialPost" => 1, "StiPost" => 2 }
    actual = Post.group(:type).order(:count).limit(2).maximum(:comments_count)
    assert_equal expected, actual
  end if current_adapter?(:PostgreSQLAdapter)

  def test_group_by_with_limit
    expected = { "StiPost" => 3, "SpecialPost" => 1 }
    actual = Post.includes(:comments).group(:type).order(type: :desc).limit(2).count("comments.id")
    assert_equal expected, actual
  end

  def test_group_by_with_offset
    expected = { "SpecialPost" => 1, "Post" => 8 }
    actual = Post.includes(:comments).group(:type).order(type: :desc).offset(1).count("comments.id")
    assert_equal expected, actual
  end

  def test_group_by_with_limit_and_offset
    expected = { "SpecialPost" => 1 }
    actual = Post.includes(:comments).group(:type).order(type: :desc).offset(1).limit(1).count("comments.id")
    assert_equal expected, actual
  end

  def test_group_by_with_quoted_count_and_order_by_alias
    expected = { "SpecialPost" => 1, "StiPost" => 1, "Post" => 9 }
    actual = Post.group(:type).order("count_posts_id").count(quote_table_name("posts.id"))
    assert_equal expected, actual
  end

  def test_pluck_not_auto_table_name_prefix_if_column_included
    Company.create!(name: "test", contracts: [Contract.new(developer_id: 7)])
    ids = Company.includes(:contracts).pluck(:developer_id)
    assert_equal Company.count, ids.length
    assert_equal [7], ids.compact
  end

  def test_pluck_multiple_columns
    assert_equal [
      [1, "The First Topic"], [2, "The Second Topic of the day"],
      [3, "The Third Topic of the day"], [4, "The Fourth Topic of the day"],
      [5, "The Fifth Topic of the day"]
    ], Topic.order(:id).pluck(:id, :title)
    assert_equal [
      [1, "The First Topic", "David"], [2, "The Second Topic of the day", "Mary"],
      [3, "The Third Topic of the day", "Carl"], [4, "The Fourth Topic of the day", "Carl"],
      [5, "The Fifth Topic of the day", "Jason"]
    ], Topic.order(:id).pluck(:id, :title, :author_name)
  end

  def test_pluck_with_multiple_columns_and_selection_clause
    assert_equal [[1, 50], [2, 50], [3, 50], [4, 60], [5, 55], [6, 53]],
      Account.order(:id).pluck("id, credit_limit")
  end

  def test_pluck_with_line_endings
    assert_equal [[1, 50], [2, 50], [3, 50], [4, 60], [5, 55], [6, 53]],
      Account.order(:id).pluck("id, credit_limit\n")
  end

  def test_pluck_with_multiple_columns_and_includes
    Company.create!(name: "test", contracts: [Contract.new(developer_id: 7)])
    companies_and_developers = Company.order("companies.id").includes(:contracts).pluck(:name, :developer_id)

    assert_equal Company.count, companies_and_developers.length
    assert_equal ["37signals", nil], companies_and_developers.first
    assert_equal ["test", 7], companies_and_developers.last
  end

  def test_pluck_with_reserved_words
    Possession.create!(where: "Over There")

    assert_equal ["Over There"], Possession.pluck(:where)
  end

  def test_pluck_replaces_select_clause
    takes_relation = Topic.select(:approved, :id).order(:id)
    assert_equal [1, 2, 3, 4, 5], takes_relation.pluck(:id)
    assert_equal [false, true, true, true, true], takes_relation.pluck(:approved)
  end

  def test_pluck_with_qualified_name_on_loaded
    topics = Topic.joins(:replies).order(:id)

    assert_not_predicate topics, :loaded?
    assert_equal [[1, 2], [3, 4]], topics.pluck("topics.id", "replies.id")

    topics.load

    assert_predicate topics, :loaded?
    assert_equal [[1, 2], [3, 4]], topics.pluck("topics.id", "replies.id")
  end

  def test_pluck_columns_with_same_name
    expected = [["The First Topic", "The Second Topic of the day"], ["The Third Topic of the day", "The Fourth Topic of the day"]]
    actual = Topic.joins(:replies).order(:id)
      .pluck("topics.title", "replies_topics.title")
    assert_equal expected, actual
  end

  def test_pluck_functions_with_alias
    assert_equal [
      [1, "The First Topic"], [2, "The Second Topic of the day"],
      [3, "The Third Topic of the day"], [4, "The Fourth Topic of the day"],
      [5, "The Fifth Topic of the day"]
    ], Topic.order(:id).pluck(
      Arel.sql("COALESCE(id, 0) id"),
      Arel.sql("COALESCE(title, 'untitled') title")
    )
  end

  def test_pluck_functions_without_alias
    expected = [
      [1, "The First Topic"],
      [2, "The Second Topic of the day"],
      [3, "The Third Topic of the day"],
      [4, "The Fourth Topic of the day"],
      [5, "The Fifth Topic of the day"]
    ]

    assert_equal expected, Topic.order(:id).pluck(
      Arel.sql("COALESCE(id, 0)"),
      Arel.sql("COALESCE(title, 'untitled')")
    )
  end

  def test_calculation_with_polymorphic_relation
    part = ShipPart.create!(name: "has trinket")
    part.trinkets.create!

    assert_equal part.id, ShipPart.joins(:trinkets).sum(:id)
    assert_async_equal part.id, ShipPart.joins(:trinkets).async_sum(:id)
  end

  def test_calculation_with_query_cache
    ShipPart.cache do
      count = ShipPart.count
      assert_async_equal count, ShipPart.async_count
    end

    ShipPart.cache do
      count = ShipPart.async_count
      assert_async_equal count.value, ShipPart.async_count
    end
  end

  def test_pluck_joined_with_polymorphic_relation
    part = ShipPart.create!(name: "has trinket")
    part.trinkets.create!

    assert_equal [part.id], ShipPart.joins(:trinkets).pluck(:id)
    assert_async_equal [part.id], ShipPart.joins(:trinkets).async_pluck(:id)
  end

  def test_pluck_loaded_relation
    companies = Company.order(:id).limit(3).load

    assert_queries_count(0) do
      assert_equal ["37signals", "Summit", "Microsoft"], companies.pluck(:name)
    end
  end

  def test_pluck_loaded_relation_multiple_columns
    companies = Company.order(:id).limit(3).load

    assert_queries_count(0) do
      assert_equal [[1, "37signals"], [2, "Summit"], [3, "Microsoft"]], companies.pluck(:id, :name)
    end
  end

  def test_pluck_loaded_relation_sql_fragment
    companies = Company.order(:name).limit(3).load

    assert_queries_count(1) do
      assert_equal ["37signals", "Apex", "Ex Nihilo"], companies.pluck(Arel.sql("DISTINCT name"))
    end
  end

  def test_pluck_loaded_relation_aliased_attribute
    companies = Company.order(:id).limit(3).load

    assert_queries_count(0) do
      assert_equal ["37signals", "Summit", "Microsoft"], companies.pluck(:new_name)
    end
  end

  def test_pick_one
    assert_equal "The First Topic", Topic.order(:id).pick(:heading)
    assert_no_queries do
      assert_nil Topic.none.pick(:heading)
      assert_nil Topic.where(id: 9999999999999999999).pick(:heading)
      assert_async_equal nil, Topic.none.async_pick(:heading)
      assert_async_equal nil, Topic.where(id: 9999999999999999999).async_pick(:heading)
    end

    assert_async_equal "The First Topic", Topic.order(:id).async_pick(:heading)
  end

  def test_pick_two
    assert_equal ["David", "david@loudthinking.com"], Topic.order(:id).pick(:author_name, :author_email_address)
    assert_no_queries do
      assert_nil Topic.none.pick(:author_name, :author_email_address)
      assert_nil Topic.where(id: 9999999999999999999).pick(:author_name, :author_email_address)
    end

    assert_async_equal ["David", "david@loudthinking.com"], Topic.order(:id).async_pick(:author_name, :author_email_address)
  end

  def test_pick_delegate_to_all
    cool_first = minivans(:cool_first)
    assert_equal cool_first.color, Minivan.pick(:color)
  end

  def test_pick_loaded_relation
    companies = Company.order(:id).limit(3).load

    assert_no_queries do
      assert_equal "37signals", companies.pick(:name)
    end

    assert_async_equal "37signals", companies.async_pick(:name)
  end

  def test_pick_loaded_relation_multiple_columns
    companies = Company.order(:id).limit(3).load

    assert_no_queries do
      assert_equal [1, "37signals"], companies.pick(:id, :name)
    end
  end

  def test_pick_loaded_relation_sql_fragment
    companies = Company.order(:name).limit(3).load

    assert_queries_count 1 do
      assert_equal "37signals", companies.pick(Arel.sql("DISTINCT name"))
    end
  end

  def test_pick_loaded_relation_aliased_attribute
    companies = Company.order(:id).limit(3).load

    assert_no_queries do
      assert_equal "37signals", companies.pick(:new_name)
    end
  end

  def test_pick_aggregation_with_includes_joins_limit_and_empty_table
    Post.delete_all
    Comment.delete_all

    assert_equal [nil, 0], Post.includes(:comments).joins(:comments).pick(Arel.sql("MAX(posts.id), COUNT(*)"))
  end

  def test_pick_with_eager_load_leaves_out_unreferenced_joins
    first, second = Post.order(:id).first(2)
    posts = Post.eager_load(:comments).order(:id)

    queries = capture_sql do
      assert_equal first.title, posts.pick(:title)
      assert_equal [second.id, second.title], posts.offset(1).pick(:id, :title)
      assert_async_equal first.title, posts.async_pick(:title)
    end

    assert_equal 3, queries.size
    queries.each { |sql| assert_no_match(/JOIN/, sql) }
  end

  def test_pick_with_eager_load_referring_to_joined_table
    post = posts(:welcome)
    last_comment = post.comments.order(:id).last
    posts = Post.eager_load(:comments).where(comments: { post_id: post.id })

    assert_queries_count(1) do
      assert_equal post.title, posts.order("comments.id").pick(:title)
    end
    assert_queries_count(1) do
      assert_equal last_comment.id, posts.order("comments.id DESC").pick("comments.id")
    end
  end

  def test_pick_with_distinct_eager_load_and_offset_skips_distinct_values
    posts = Post.distinct.order(:author_id)
    author_ids = posts.pluck(:author_id)
    posts = posts.eager_load(:author)

    queries = capture_sql do
      assert_equal author_ids.first, posts.pick(:author_id)
      assert_equal author_ids.third, posts.offset(2).pick(:author_id)
      assert_async_equal author_ids.third, posts.offset(2).async_pick(:author_id)
    end

    assert_equal 3, queries.size
    queries.each { |sql| assert_no_match(/JOIN/, sql) }
  end

  def test_pick_with_distinct_eager_load_of_a_collection_and_offset_skips_records
    post = Post.order(:id).third

    assert_queries_count(1) do
      assert_equal post.author_id, Post.eager_load(:comments).distinct.order(:id).offset(2).pick(:author_id)
    end
  end

  def test_pick_with_eager_load_and_offset_skips_records
    posts = Post.eager_load(:comments).where.not(comments: { id: nil }).order(:id)

    assert_equal posts(:thinking).title, posts.offset(1).pick(:title)
  end

  def test_grouped_calculation_with_polymorphic_relation
    part = ShipPart.create!(name: "has trinket")
    part.trinkets.create!

    assert_equal({ "has trinket" => part.id }, ShipPart.joins(:trinkets).group("ship_parts.name").sum(:id))
  end

  def test_calculation_grouped_by_association_doesnt_error_when_no_records_have_association
    Client.update_all(client_of: nil)
    assert_equal({ nil => Client.count }, Client.group(:firm).count)
  end

  def test_should_reference_correct_aliases_while_joining_tables_of_has_many_through_association
    assert_nothing_raised do
      developer = Developer.create!(name: "developer")
      developer.ratings.includes(comment: :post).where(posts: { id: 1 }).count
    end
  end

  def test_sum_uses_enumerable_version_when_block_is_given
    block_called = false
    relation = Client.all.load

    assert_no_queries do
      assert_equal 0, relation.sum { block_called = true; 0 }
    end
    assert block_called
  end

  def test_having_with_strong_parameters
    params = ProtectedParams.new(credit_limit: "50")

    assert_raises(ActiveModel::ForbiddenAttributesError) do
      Account.group(:id).having(params)
    end

    result = Account.group(:id).having(params.permit!)
    assert_equal 50, result[0].credit_limit
    assert_equal 50, result[1].credit_limit
    assert_equal 50, result[2].credit_limit
  end

  def test_count_takes_attribute_type_precedence_over_database_type
    assert_called(
      Account.lease_connection, :select_all,
      returns: ActiveRecord::Result.new(["count"], [["10"]])
    ) do
      result = Account.count
      assert_equal 10, result
      assert_instance_of Integer, result
    end
  end

  def test_sum_takes_attribute_type_precedence_over_database_type
    assert_called(
      Account.lease_connection, :select_all,
      returns: ActiveRecord::Result.new(["sum"], [[10.to_d]])
    ) do
      result = Account.sum(:credit_limit)
      assert_equal 10, result
      assert_instance_of Integer, result
    end
  end

  def test_group_by_attribute_with_custom_type
    assert_equal({ "proposed" => 2, "published" => 2 }, Book.group(:status).count)
  end

  def test_aggregate_attribute_on_enum_type
    assert_equal 4, Book.sum(:status)
    assert_equal 1, Book.sum(:difficulty)
    assert_equal 0, Book.minimum(:difficulty)
    assert_equal 1, Book.maximum(:difficulty)
    assert_equal({ "proposed" => 0, "published" => 4 }, Book.group(:status).sum(:status))
    assert_equal({ "proposed" => 0, "published" => 1 }, Book.group(:status).sum(:difficulty))
    assert_equal({ "proposed" => 0, "published" => 0 }, Book.group(:status).minimum(:difficulty))
    assert_equal({ "proposed" => 0, "published" => 1 }, Book.group(:status).maximum(:difficulty))
  end

  def test_minimum_and_maximum_on_non_numeric_type
    assert_equal Date.new(2004, 4, 15), Topic.minimum(:last_read)
    assert_equal Date.new(2004, 4, 15), Topic.maximum(:last_read)
    assert_equal({ false => Date.new(2004, 4, 15), true => nil }, Topic.group(:approved).minimum(:last_read))
    assert_equal({ false => Date.new(2004, 4, 15), true => nil }, Topic.group(:approved).maximum(:last_read))
  end

  def test_minimum_and_maximum_on_time_attributes
    assert_minimum_and_maximum_on_time_attributes(Time)
  end

  def test_minimum_and_maximum_on_tz_aware_attributes
    with_timezone_config aware_attributes: true, zone: "Pacific Time (US & Canada)" do
      Topic.reset_column_information
      assert_minimum_and_maximum_on_time_attributes(ActiveSupport::TimeWithZone)
    end
  ensure
    Topic.reset_column_information
  end

  def assert_minimum_and_maximum_on_time_attributes(time_class)
    actual = Topic.minimum(:written_on)
    assert_equal Time.utc(2003, 7, 16, 14, 28, 11, 223300), actual
    assert_instance_of time_class, actual

    actual = Topic.maximum(:written_on)
    assert_equal Time.utc(2013, 7, 13, 11, 11, 0, 9900), actual
    assert_instance_of time_class, actual

    expected = {
      false => Time.utc(2003, 7, 16, 14, 28, 11, 223300),
      true => Time.utc(2004, 7, 15, 14, 28, 0, 9900),
    }
    actual = Topic.group(:approved).minimum(:written_on)
    assert_equal expected, actual
    assert_instance_of time_class, actual[true]
    assert_instance_of time_class, actual[true]

    expected = {
      false => Time.utc(2003, 7, 16, 14, 28, 11, 223300),
      true => Time.utc(2013, 7, 13, 11, 11, 0, 9900),
    }
    actual = Topic.group(:approved).maximum(:written_on)
    assert_equal expected, actual
    assert_instance_of time_class, actual[true]
    assert_instance_of time_class, actual[true]

    assert_minimum_and_maximum_on_time_attributes_joins_with_column(time_class, :"topics.written_on")
    assert_minimum_and_maximum_on_time_attributes_joins_with_column(time_class, :written_on)
  end
  private :assert_minimum_and_maximum_on_time_attributes

  def assert_minimum_and_maximum_on_time_attributes_joins_with_column(time_class, column)
    actual = Author.joins(:topics).maximum(column)
    assert_equal Time.utc(2004, 7, 15, 14, 28, 0, 9900), actual
    assert_instance_of time_class, actual

    actual = Author.joins(:topics).minimum(column)
    assert_equal Time.utc(2003, 7, 16, 14, 28, 11, 223300), actual
    assert_instance_of time_class, actual

    expected = {
      1 => Time.utc(2003, 7, 16, 14, 28, 11, 223300),
      2 => Time.utc(2004, 7, 15, 14, 28, 0, 9900),
    }

    actual = Author.joins(:topics).group(:id).maximum(column)
    assert_equal expected, actual
    assert_instance_of time_class, actual[1]
    assert_instance_of time_class, actual[2]

    actual = Author.joins(:topics).group(:id).minimum(column)
    assert_equal expected, actual
    assert_instance_of time_class, actual[1]
    assert_instance_of time_class, actual[2]
  end
  private :assert_minimum_and_maximum_on_time_attributes_joins_with_column

  def test_select_avg_with_group_by_as_virtual_attribute_with_sql
    rails_core = companies(:rails_core)

    sql = <<~SQL
      SELECT firm_id, AVG(credit_limit) AS avg_credit_limit
      FROM accounts
      WHERE firm_id = ?
      GROUP BY firm_id
      LIMIT 1
    SQL

    account = Account.find_by_sql([sql, rails_core]).first

    # id was not selected, so it should be nil
    # (cannot select id because it wasn't used in the GROUP BY clause)
    assert_nil account.id

    # firm_id was explicitly selected, so it should be present
    assert_equal(rails_core, account.firm)

    # avg_credit_limit should be present as a virtual attribute
    assert_equal(52.5, account.avg_credit_limit)
  end

  def test_select_avg_with_group_by_as_virtual_attribute_with_ar
    rails_core = companies(:rails_core)

    account = Account
      .select(:firm_id, "AVG(credit_limit) AS avg_credit_limit")
      .where(firm: rails_core)
      .group(:firm_id)
      .take!

    # id was not selected, so it should be nil
    # (cannot select id because it wasn't used in the GROUP BY clause)
    assert_nil account.id

    # firm_id was explicitly selected, so it should be present
    assert_equal(rails_core, account.firm)

    # avg_credit_limit should be present as a virtual attribute
    assert_equal(52.5, account.avg_credit_limit)
  end

  def test_select_avg_with_joins_and_group_by_as_virtual_attribute_with_sql
    rails_core = companies(:rails_core)

    sql = <<~SQL
      SELECT companies.*, AVG(accounts.credit_limit) AS avg_credit_limit
      FROM companies
      INNER JOIN accounts ON companies.id = accounts.firm_id
      WHERE companies.id = ?
      GROUP BY companies.id
      LIMIT 1
    SQL

    firm = DependentFirm.find_by_sql([sql, rails_core]).first

    # all the DependentFirm attributes should be present
    assert_equal rails_core, firm
    assert_equal rails_core.name, firm.name

    # avg_credit_limit should be present as a virtual attribute
    assert_equal(52.5, firm.avg_credit_limit)
  end

  def test_select_avg_with_joins_and_group_by_as_virtual_attribute_with_ar
    rails_core = companies(:rails_core)

    firm = DependentFirm
      .select("companies.*", "AVG(accounts.credit_limit) AS avg_credit_limit")
      .where(id: rails_core)
      .joins(:account)
      .group(:id)
      .take!

    # all the DependentFirm attributes should be present
    assert_equal rails_core, firm
    assert_equal rails_core.name, firm.name

    # avg_credit_limit should be present as a virtual attribute
    assert_equal(52.5, firm.avg_credit_limit)
  end

  def test_count_with_block_and_column_name_raises_an_error
    assert_raises(ArgumentError) do
      Account.count(:firm_id) { true }
    end
  end

  test "#skip_query_cache! for #pluck" do
    Account.cache do
      assert_queries_count(1) do
        Account.pluck(:credit_limit)
        Account.pluck(:credit_limit)
      end

      assert_queries_count(2) do
        Account.all.skip_query_cache!.pluck(:credit_limit)
        Account.all.skip_query_cache!.pluck(:credit_limit)
      end
    end
  end

  test "#skip_query_cache! for #ids" do
    Account.cache do
      assert_queries_count(1) do
        Account.ids
        Account.ids
      end

      assert_queries_count(2) do
        Account.all.skip_query_cache!.ids
        Account.all.skip_query_cache!.ids
      end
    end
  end

  test "#skip_query_cache! for a simple calculation" do
    Account.cache do
      assert_queries_count(1) do
        Account.calculate(:sum, :credit_limit)
        Account.calculate(:sum, :credit_limit)
      end

      assert_queries_count(2) do
        Account.all.skip_query_cache!.calculate(:sum, :credit_limit)
        Account.all.skip_query_cache!.calculate(:sum, :credit_limit)
      end
    end
  end

  test "#skip_query_cache! for a grouped calculation" do
    Account.cache do
      assert_queries_count(1) do
        Account.group(:firm_id).calculate(:sum, :credit_limit)
        Account.group(:firm_id).calculate(:sum, :credit_limit)
      end

      assert_queries_count(2) do
        Account.all.skip_query_cache!.group(:firm_id).calculate(:sum, :credit_limit)
        Account.all.skip_query_cache!.group(:firm_id).calculate(:sum, :credit_limit)
      end
    end
  end

  test "group alias is properly quoted" do
    assert_nothing_raised do
      NeedQuoting.group(:name).count
    end
  end
end
