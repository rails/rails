*   Fix the counter cache of the source association when deleting several records
    from a `has_many :through`, or a record that is in it more than once.

    ```ruby
    class Categorization < ActiveRecord::Base
      belongs_to :author
      belongs_to :category, counter_cache: true
    end

    author.categories << general << general
    author.categories.delete(general)

    general.reload.categorizations_count
    # Before: 1
    # After:  0
    ```

    The counter of a record that isn't in the association was also decremented, if
    another record was deleted in the same call.

    *Naman Singh*

*   Fix the counter cache not being decremented when a `has_one` record with
    `dependent: :delete` is replaced or removed.

    ```ruby
    class User < ActiveRecord::Base
      has_one :profile, dependent: :delete
    end

    class Profile < ActiveRecord::Base
      belongs_to :user, counter_cache: true
    end

    user.create_profile!
    user.profile = Profile.new
    user.profiles_count
    # Before: 2
    # After:  1
    ```

    *Rafael Mendonça França*

*   Fix nested transactions raising `ActiveRecord::TransactionIsolationError` inside
    `ActiveRecord.with_transaction_isolation_level` and
    `with_pool_transaction_isolation_level`.

    The isolation level now applies only to the outermost transaction.

    ```ruby
    ActiveRecord.with_transaction_isolation_level(:read_committed) do
      Tag.transaction do
        # Before: cannot set transaction isolation in a nested transaction
        Tag.create_or_find_by!(name: "rails")
      end
    end
    ```

    *Rafael Mendonça França*

*   Fix the counter cache not being decremented when a `has_one` record with
    `dependent: :destroy` is replaced or removed.

    ```ruby
    class User < ActiveRecord::Base
      has_one :profile, dependent: :destroy
    end

    class Profile < ActiveRecord::Base
      belongs_to :user, counter_cache: true
    end

    user.create_profile!
    user.profile = Profile.new
    user.profiles_count
    # Before: 2
    # After:  1
    ```

    *Rafael Mendonça França*

*   Fix `joins` of an association whose scope ends in a SQL join and has a
    condition on a joined table.

    The condition was added to the end of the SQL. After an `OR` it didn't apply
    to every record, and after a join without an `ON` the query was invalid.

    ```ruby
    class Author < ActiveRecord::Base
      has_many :featured_books, -> {
        joins("INNER JOIN shelves ON shelves.id = books.shelf_id OR shelves.id = books.old_shelf_id")
          .where(shelves: { featured: true })
      }, class_name: "Book"
    end

    Author.joins(:featured_books)
    # Before: also authors whose books are only on shelves that aren't featured
    # After:  only authors with a book on a featured shelf
    ```

    *Rafael Mendonça França*

*   Fix `joins`, `left_joins` and `eager_load` leaving out the joins of an
    association scope that compares its own column with one of a joined table,
    in that order.

    ```ruby
    class Author < ActiveRecord::Base
      has_many :comments
      has_many :self_commented_posts, -> {
        joins(:comments).where(Post.arel_table[:author_id].eq(Comment.arel_table[:author_id]))
      }, class_name: "Post"
    end

    Author.joins(:self_commented_posts)
    # Before: no such column: comments.author_id
    # After:  the authors who commented on their own posts
    ```

    If the query joined `comments` itself, the scope was compared with that join
    instead, so `Author.joins(:comments).joins(:self_commented_posts)` also
    joined posts without a comment by their author. It no longer does. To compare
    with a table that the query joins, leave `joins` out of the scope.

    *Ryuta Kamizono*

*   Fix using a relation loaded with `load_async` in another query canceling its
    own query.

    If the query hadn't started yet, reading the relation afterwards raised:

    ```ruby
    posts = Post.order(:title).load_async
    first_posts = posts.limit(3).to_a

    posts.to_a
    # Before: raises ActiveRecord::FutureResult::Canceled
    # After:  the posts
    ```

    *Rafael Mendonça França*

*   Don't mark a serialized attribute as changed when its stored value is only
    encoded differently from what the coder writes.

    Reading a serialized or `store` attribute compared the stored bytes with a
    fresh encoding of the value, so a value encoded any other way made the record
    dirty as soon as it was read: JSON written with the HTML escaping
    `ActiveRecord::Coders::JSON` used before 8.1.4 or by a database's own JSON
    functions (`{"identified": true}`), and an empty value stored as `{}` instead
    of `NULL`. Every such record issued a needless UPDATE when saved, and Active
    Storage didn't save a preview image attached to such a blob, because `attach`
    defers saving a record that already has changes. When the bytes differ, the
    loaded values are now compared, and equal ones by what the coder writes.

    *Andrew K. Fader*

*   Fix loading a `has_many` with `autosave: true` losing unsaved changes.

    Loading the association leaves out the saved records it held in memory that
    the database didn't return, so saving the owner didn't save their changes.

    ```ruby
    class Member < ActiveRecord::Base
      has_many :favorites, -> { where(favorite: true) }, class_name: "Membership", autosave: true
    end

    membership = member.favorites.create!(favorite: false)
    membership.favorite = true
    member.favorites.to_a # => []
    member.save!

    # Before
    membership.reload.favorite # => false

    # After
    membership.reload.favorite # => true
    ```

    *Rafael Mendonça França*

*   Bump the minimum version of the `pg` gem to 1.3.

    Earlier versions cannot be used with Ruby 3.3, the oldest Ruby version
    that Rails supports.

    *Yasuo Honda*

*   Fix `eager_load` and `joins` of a nested `has_many :through` with a
    `source_type:` ignoring the scope of the source association.

    ```ruby
    class Tag < ActiveRecord::Base
      has_many :featured_taggings, -> { where(featured: true) }, class_name: "Tagging"
    end

    class Shop < ActiveRecord::Base
      has_many :tags
      has_many :featured_taggings, through: :tags
      has_many :posts, through: :featured_taggings, source: :taggable, source_type: "Post"
    end
    ```

    `Shop.eager_load(:posts)` and `Shop.joins(:posts)` also returned the posts
    of taggings that are not featured. They now return the same posts as
    `shop.posts` and `Shop.preload(:posts)`.

    *Ryuta Kamizono*

*   Keep an assigned `id` when creating a record fails.

    The `id` was reset with the rest of the record state, even if the record was
    never inserted, while the other assigned attributes were kept.

    ```ruby
    post = Post.new
    post.update(id: 1000, title: nil) # => false

    # Before
    post.id # => nil

    # After
    post.id # => 1000
    ```

    If creating the record failed because the `id` is already taken, saving it
    again raises `ActiveRecord::RecordNotUnique` again, instead of inserting it
    with a generated `id`.

    *Ryuta Kamizono*

*   Fix counter caches of namespaced models, and of models defined after the
    `belongs_to`, being written like other attributes.

    ```ruby
    module Shop
      class Category < ActiveRecord::Base
        has_many :links
      end

      class Link < ActiveRecord::Base
        belongs_to :category, counter_cache: true
      end
    end

    category.links_count # => 1
    category.update!(links_count: 7)
    category.reload.links_count
    # Before: 7
    # After:  1
    ```

    `belongs_to` looked for a top-level `Category`, and only when it was
    defined, so `Shop::Category` didn't know that `links_count` is a counter
    cache.

    Fixes #55133.

    *Rafael Mendonça França*

*   Match `NULL` rows when a query value normalizes to `nil` and the attribute
    is encrypted more than once.

    With `normalizes :name, with: ->(name) { name.presence }` and two
    deterministic `encrypts :name`, `where(name: "")` found nothing. It now
    finds records whose name is `NULL`, as it does with one `encrypts`.

    *Rafael Mendonça França*

*   Fix `size` of a `has_many` with `autosave: true` losing unsaved changes.

    When no record in the database matched the association, `size` dropped the
    saved records it held in memory, so saving the owner didn't save their changes.

    ```ruby
    class Member < ActiveRecord::Base
      has_many :favorites, -> { where(favorite: true) }, class_name: "Membership", autosave: true
    end

    membership = member.favorites.create!(favorite: false)
    membership.favorite = true
    member.favorites.size # => 0
    member.save!

    # Before
    membership.reload.favorite # => false

    # After
    membership.reload.favorite # => true
    ```

    *Rafael Mendonça França*

*   Fix merging a `disable_joins` association with an `offset` into another
    relation.

    The records are sorted in Ruby if the association goes through an ordered
    one, but the merged query applied the `offset` without that order:

    ```ruby
    class Author < ActiveRecord::Base
      has_many :posts, -> { order(:position) }
      has_many :comments, through: :posts, disable_joins: true
    end

    Comment.merge(author.comments.offset(1))
    # Before: skips whichever comment the database returns first
    # After:  skips the comment of the first post
    ```

    *Ryuta Kamizono*

*   Return a relation from `limit` on a `disable_joins` association that goes
    through an ordered one.

    It returned an array, so chaining on it raised, and so did `find`,
    `find_by`, `take`, and `last`, which use it.

    ```ruby
    class Author < ActiveRecord::Base
      has_many :posts, -> { order(:position) }
      has_many :comments, through: :posts, disable_joins: true
    end

    author.comments.limit(2).where(spam: false)
    # Before: raises NoMethodError
    # After:  the first two that aren't spam, in the order of the posts
    ```

    *Thomas Klemm*

*   Fix `FrozenError` when replacing a `has_one` with a record that can't be saved.

    It was raised if the previous record was destroyed, by `dependent: :destroy`
    or `dependent: :delete`, or already before the assignment:

    ```ruby
    class User < ActiveRecord::Base
      has_one :profile, dependent: :destroy
    end

    user.profile = Profile.new(name: nil) # invalid
    # Before: FrozenError: can't modify frozen attributes
    # After:  ActiveRecord::RecordNotSaved: Failed to save the new associated profile.
    ```

    *Andrei Fedoseev*

*   Fix `distinct` subqueries ordered by a column they do not select on
    PostgreSQL.

    The order is left out without a limit, as it doesn't change which values of a
    column the subquery returns. It is kept if the `select` has anything but
    columns, such as SQL.

    ```ruby
    Author.where(id: Post.distinct.select(:author_id).order(:created_at))
    # Before: raises ActiveRecord::StatementInvalid
    # After:  the authors of the posts
    ```

    *Ryuta Kamizono*

*   Fix a `has_one :through` of a new record staying `nil` once it was read.

    Records it goes through that were added after the read were missed until a
    reload, even after the save:

    ```ruby
    member = Member.new
    member.club # => nil
    member.build_membership(club: club)
    member.save!

    # Before
    member.club # => nil

    # After
    member.club # => club
    ```

    *Ryuta Kamizono*

*   Return a record from a `disable_joins` association as often as a join does.

    A record that more than one record in between points to was returned once,
    while the same association with joins, or preloaded, returns it each time.

    ```ruby
    class User < ActiveRecord::Base
      has_many :memberships
      has_many :clubs, through: :memberships, disable_joins: true
    end

    # The user has two memberships of club "a", and one of club "b".
    user.clubs.count
    # Before: 2
    # After:  3
    ```

    Use `distinct` to return each record once.

    *Ryuta Kamizono*

*   Fix `offset`, `select`, `pluck`, and `ids` on a `disable_joins` association
    that goes through an ordered one.

    The records are sorted in Ruby by the order of the earlier association,
    which these ignored, or failed without the column to sort by.

    ```ruby
    class Author < ActiveRecord::Base
      has_many :posts, -> { order(:position) }
      has_many :comments, through: :posts, disable_joins: true
    end

    # In the order of the posts, the comments are 2, 3, 1.
    author.comments.ids
    # Before: [1, 2, 3]
    # After:  [2, 3, 1]
    ```

    *Ryuta Kamizono*

*   Apply the `limit` and `offset` of a `disable_joins` association's scope when
    it goes through an ordered association.

    ```ruby
    class Author < ActiveRecord::Base
      has_many :posts, -> { order(:position) }
      has_many :latest_comments, -> { limit(2) }, through: :posts, source: :comments, disable_joins: true
    end

    author.latest_comments.to_a
    # Before: all the comments of the author's posts
    # After:  the first two, in the order of the posts
    ```

    *Ryuta Kamizono*

*   Fix `collection_ids` of a new record staying empty after it is saved.

    An empty list read before the save was remembered, so records inserted
    afterwards were missed until a reload, by `size` and `empty?` too:

    ```ruby
    post = Post.new(title: "t", body: "b")
    post.comment_ids # => []
    post.save!
    Comment.insert!({ post_id: post.id, body: "inserted" })

    # Before
    post.comment_ids   # => []
    post.comments.size # => 0

    # After
    post.comment_ids   # => [1]
    post.comments.size # => 1
    ```

    *Ryuta Kamizono*

*   Fix `count` with `group` and `having` on relations with `eager_load` or
    `includes` on PostgreSQL and MySQL.

    The primary key was selected next to the count, which raised an error unless
    the query was grouped by it:

    ```ruby
    Post.eager_load(:author).group(:title).having("MAX(posts.tags_count) > 10").count
    ```

    ```sql
    -- Before
    SELECT COUNT(DISTINCT posts.id), posts.id, posts.title FROM posts ...
    GROUP BY posts.title HAVING (MAX(posts.tags_count) > 10)
    -- After
    SELECT COUNT(DISTINCT posts.id), posts.title FROM posts ...
    GROUP BY posts.title HAVING (MAX(posts.tags_count) > 10)
    ```

    *Rafael Mendonça França*

*   Fix preloading a `has_many :through` association whose scope has conditions
    leaving only the matching records in the source association of the records
    in between.

    ```ruby
    class Author < ActiveRecord::Base
      has_many :posts
      has_many :good_comments, -> { where(score: 5) }, through: :posts, source: :comments
    end

    author = Author.preload(:good_comments).first
    author.good_comments.first.post.comments
    # Before: only the comments of the post with a score of 5
    # After:  all comments of the post
    ```

    *Naman Singh*

*   Fix a `has_many :through` returning the same record several times if the
    scope of the association it goes through joins its source.

    ```ruby
    class User < ActiveRecord::Base
      has_many :pricey_orders, -> { joins(:items).where("items.price": 100..) }, class_name: "Order"
      has_many :pricey_items, through: :pricey_orders, source: :items
    end

    user.pricey_items
    ```

    A pricey item was returned once for each item of its order, and `find` with
    several ids raised `ActiveRecord::RecordNotFound`. Each is now returned
    once, as `User.joins(:pricey_items)` joins it.

    *Rafael Mendonça França*

*   Don't increment the counter cache in memory when `create` on a `has_many`
    without a detected inverse fails to save the record.

    *Rafael Mendonça França*

*   Fix `size` of a `has_many` with a counter cache and no detected inverse after
    its records are saved or destroyed.

    These changes don't always reach the counter in the owner's memory. Once a
    record was saved or removed through the collection, count in the database.

    ```ruby
    class Topic < ActiveRecord::Base
      has_many :replies, foreign_key: :parent_id
    end

    class Reply < ActiveRecord::Base
      belongs_to :topic, foreign_key: :parent_id, counter_cache: true
    end

    topic.replies.size # => 2
    topic.replies.build.save!

    # Before
    topic.replies.size # => 2

    # After
    topic.replies.size # => 3
    ```

    *Rafael Mendonça França*

*   Fix `size` of a `has_many` whose model has a `default_scope` with `group`.

    It returned a hash with the size of each group, or raised an error if the
    association has a limit or already holds records. Now it returns the number
    of groups.

    *Rafael Mendonça França*

*   Fix `count` of a column with a `limit` or `offset` on relations with
    `eager_load` or `includes` of a singular association.

    The order was left out and the limit was of distinct values instead of
    records, so values of other records could be counted:

    ```ruby
    Post.eager_load(:author).order(id: :desc).limit(3).count(:author_id)
    ```

    ```sql
    -- Before
    SELECT COUNT(count_column) FROM (
      SELECT DISTINCT posts.author_id AS count_column FROM posts
      LEFT OUTER JOIN authors ON authors.id = posts.author_id
      LIMIT 3)
    -- After
    SELECT COUNT(DISTINCT count_column) FROM (
      SELECT posts.author_id AS count_column FROM posts
      LEFT OUTER JOIN authors ON authors.id = posts.author_id
      ORDER BY posts.id DESC LIMIT 3)
    ```

    *Rafael Mendonça França*

*   Fix `unscope(where:)` to remove conditions on aliased attributes.

    ```ruby
    class Post < ActiveRecord::Base
      alias_attribute :text, :body
    end

    Post.where(text: "hello").unscope(where: :text)
    # Before: SELECT "posts".* FROM "posts" WHERE "posts"."body" = 'hello'
    # After:  SELECT "posts".* FROM "posts"
    ```

    *Joel CJ*

*   Fix the size in the collection cache version with `distinct`.

    The rows were counted before `DISTINCT` merged them unless the relation was
    loaded, so the version changed once it was loaded. Cache entries of the
    affected relations are invalidated once.

    ```ruby
    developers = Developer.joins(:projects).distinct

    # Before
    developers.cache_version      # => "4-20261230180050660361"
    developers.load.cache_version # => "3-20261230180050660361"

    # After
    developers.cache_version      # => "3-20261230180050660361"
    developers.load.cache_version # => "3-20261230180050660361"
    ```

    *Ryuta Kamizono*

*   Leave unreferenced joins out of `distinct.sum`, `distinct.average`, and
    `count`, `maximum` and `minimum` with `group` on relations with `eager_load`,
    if they only use columns of the model's own table.

    ```ruby
    Post.eager_load(:comments).group(:author_id).maximum(:id)
    ```

    ```sql
    -- Before
    SELECT MAX(posts.id), posts.author_id FROM posts LEFT OUTER JOIN comments ON ... GROUP BY posts.author_id
    -- After
    SELECT MAX(posts.id), posts.author_id FROM posts GROUP BY posts.author_id
    ```

    *Ryuta Kamizono*

*   Run a single query for `pick` on relations with `eager_load`, if the joins
    are not needed or the condition or the order refers to the joined tables.

    ```ruby
    Post.eager_load(:comments).order(:created_at).pick(:title)
    ```

    ```sql
    -- Before
    SELECT posts.id FROM posts ORDER BY posts.created_at LIMIT 1
    SELECT posts.title FROM posts LEFT OUTER JOIN comments ON ... WHERE posts.id = 1 ORDER BY posts.created_at
    -- After
    SELECT posts.title FROM posts ORDER BY posts.created_at LIMIT 1
    ```

    *Ryuta Kamizono*

*   Fix the size in the collection cache version with `eager_load`.

    The joined rows were counted instead of the records unless the relation was
    loaded, so the version changed once it was loaded. Cache entries of the
    affected relations are invalidated once.

    ```ruby
    developers = Developer.eager_load(:projects)

    # Before
    developers.cache_version      # => "12-20261230180050660361"
    developers.load.cache_version # => "11-20261230180050660361"

    # After
    developers.cache_version      # => "11-20261230180050660361"
    developers.load.cache_version # => "11-20261230180050660361"
    ```

    *Ryuta Kamizono*

*   Don't copy counter cache columns in `dup`.

    `dup` doesn't copy the associations, but the copy kept their counters, so
    its counter was wrong once saved.

    ```ruby
    topic.replies_count # => 1

    copy = topic.dup
    copy.save!
    copy.reload.replies.size
    # Before: 1
    # After:  0
    ```

    *Ryuta Kamizono*

*   Fix `update_all` and `delete_all` raising `NoMethodError` on MySQL for models
    with a composite primary key, for example with an `offset`, with `group` and
    `having`, or with joins and an `order`.

    ```ruby
    class Order < ActiveRecord::Base
      self.primary_key = [:shop_id, :id]
    end

    Order.order(:created_at).offset(10).delete_all
    # Before: undefined method 'name' for an instance of Array (NoMethodError)
    ```

    *Rafael Mendonça França*

*   Fix `eager_load` and `left_outer_joins` dropping the records without a match
    when the association scope joins another table.

    ```ruby
    class Post < ActiveRecord::Base
      has_many :flagged, -> { joins(:user).where(users: { flag: 1 }) }, class_name: "Comment"
    end

    Post.eager_load(:flagged)
    # Before: the posts without a flagged comment were missing
    # After: every post, with `flagged` empty for those posts, as with `preload`
    ```

    Use `joins` to load only the records that have a match. If a SQL string or an
    Arel node joins the scope to a table outside of it, such as the one of the
    owner, the records without a match are still dropped.

    *Ryuta Kamizono*

*   Leave unreferenced joins out of `IN` subqueries on relations with
    `eager_load`.

    ```ruby
    Comment.where(post_id: Post.eager_load(:author).where(published: true))
    ```

    ```sql
    -- Before
    SELECT comments.* FROM comments WHERE comments.post_id IN (
      SELECT posts.id FROM posts LEFT OUTER JOIN authors ON ... WHERE posts.published = TRUE
    )
    -- After
    SELECT comments.* FROM comments WHERE comments.post_id IN (
      SELECT posts.id FROM posts WHERE posts.published = TRUE
    )
    ```

    *Ryuta Kamizono*

*   Leave unreferenced joins out of `update_all` and `delete_all` on relations
    with `eager_load`.

    ```ruby
    Post.eager_load(:comments).where(author_id: 1).delete_all
    ```

    ```sql
    -- Before
    DELETE FROM posts WHERE posts.id IN (
      SELECT posts.id FROM posts LEFT OUTER JOIN comments ON ... WHERE posts.author_id = 1
    )
    -- After
    DELETE FROM posts WHERE posts.author_id = 1
    ```

    `update_all` keeps the joins if the updates have SQL, as it can refer to the
    joined tables.

    *Ryuta Kamizono*

*   Leave unreferenced joins out of `maximum` and `minimum` on relations with
    `eager_load` or `includes`.

    ```ruby
    Post.eager_load(:comments).maximum(:id)
    ```

    ```sql
    -- Before
    SELECT MAX(posts.id) FROM posts LEFT OUTER JOIN comments ON ...
    -- After
    SELECT MAX(posts.id) FROM posts
    ```

    *Ryuta Kamizono*

*   Find a record by its primary key in one query on relations with `eager_load`.

    ```ruby
    Post.eager_load(:comments).find(1)
    ```

    ```sql
    -- Before
    SELECT posts.id FROM posts WHERE posts.id = 1 LIMIT 1
    SELECT posts.*, comments.* FROM posts LEFT OUTER JOIN comments ON ... WHERE posts.id = 1 AND posts.id = 1
    -- After
    SELECT posts.*, comments.* FROM posts LEFT OUTER JOIN comments ON ... WHERE posts.id = 1
    ```

    *Ryuta Kamizono*

*   Read the ids of each batch in one query in `in_batches` on relations with
    `eager_load` or `includes`, and leave unreferenced joins out of it.

    ```ruby
    Post.includes(:comments).where(published: true).in_batches { |posts| ... }
    ```

    ```sql
    -- Before
    SELECT posts.id FROM posts WHERE posts.published = TRUE ORDER BY posts.id LIMIT 1000
    SELECT posts.id FROM posts LEFT OUTER JOIN comments ON ... WHERE ... AND posts.id IN (...) ORDER BY posts.id
    -- After
    SELECT posts.id FROM posts WHERE posts.published = TRUE ORDER BY posts.id LIMIT 1000
    ```

    This also fixes `in_batches` with a `limit`, which counted the joined rows. It
    could stop before the limit, or raise an error for a negative `LIMIT`.

    *Ryuta Kamizono*

*   Leave unreferenced joins out of `count`, `size`, `many?` and `one?` on
    relations with `eager_load`.

    ```ruby
    Post.eager_load(:comments).count
    ```

    ```sql
    -- Before
    SELECT COUNT(DISTINCT posts.id) FROM posts LEFT OUTER JOIN comments ON ...
    -- After
    SELECT COUNT(*) FROM posts
    ```

    With a `limit`, this takes one query instead of two.

    *Ryuta Kamizono*

*   Keep the fractional seconds of `datetime` and `time` defaults in `schema.rb`.

    A default of `"9999-12-31 23:59:59.999999"` was dumped as
    `"9999-12-31 23:59:59"`, so databases created from the schema had a
    different default.

    *Mansur Akhmadi*

*   Leave unreferenced joins out of `distinct.pluck` on relations with
    `eager_load`, if only columns of the model's own table are plucked.

    ```ruby
    Post.eager_load(:comments).distinct.pluck(:author_id)
    ```

    ```sql
    -- Before
    SELECT DISTINCT posts.author_id FROM posts LEFT OUTER JOIN comments ON ...
    -- After
    SELECT DISTINCT posts.author_id FROM posts
    ```

    *Ryuta Kamizono*

*   Leave unreferenced joins out of `ids` on relations with `eager_load`.

    ```ruby
    Post.eager_load(:comments).order(:title).limit(20).ids
    ```

    ```sql
    -- Before
    SELECT posts.id FROM posts LEFT OUTER JOIN comments ON ... GROUP BY posts.id ORDER BY posts.title LIMIT 20
    -- After
    SELECT posts.id FROM posts ORDER BY posts.title LIMIT 20
    ```

    *Ryuta Kamizono*

*   Fix `eager_load` and `left_outer_joins` returning wrong records on MySQL if
    the scope of the association has a subquery as a condition.

    ```ruby
    class Author < ActiveRecord::Base
      has_many :flagged_posts, -> {
        where(id: Comment.where(flagged: true).select(:post_id))
      }, class_name: "Post"
    end

    Author.eager_load(:flagged_posts)
    # Before: could also load posts whose comments are not flagged
    # After:  loads only the posts with a flagged comment, like `preload`
    ```

    This works around a bug in MySQL, which can lose the conditions of a
    subquery in the `ON` clause of an outer join. An `IN` subquery there now
    gets the optimizer hint `NO_SEMIJOIN()`. `where.associated` with a block
    uses `EXISTS`, which would get slow without an index, so add
    `optimizer_hints("NO_SEMIJOIN()")` in the block if you need it there.

    *Ryuta Kamizono*

*   Leave unreferenced joins out of `exists?`, `any?` and `empty?` on relations
    with `eager_load`.

    ```ruby
    Post.eager_load(:comments).limit(20).offset(20).any?
    ```

    ```sql
    -- Before
    SELECT DISTINCT posts.id FROM posts LEFT OUTER JOIN comments ON ... LIMIT 1 OFFSET 20
    -- After
    SELECT posts.id FROM posts LIMIT 1 OFFSET 20
    ```

    *Ryuta Kamizono*

*   Fix `merge`, `rewhere`, and `unscope(where:)` not recognizing the column of a
    `where.not` condition with a range such as `1..2`, or with an array that
    contains `nil` or a range.

    ```ruby
    Post.where.not(id: 1..2).rewhere(id: 1)
    # Before: WHERE NOT (id BETWEEN 1 AND 2) AND id = 1
    # After:  WHERE id = 1

    Post.where(id: 1).merge(Post.where.not(id: [1, nil]))
    # Before: WHERE id = 1 AND NOT (id = 1 OR id IS NULL)
    # After:  WHERE NOT (id = 1 OR id IS NULL)
    ```

    This is already how `where.not(id: 1)` and `where.not(id: [1, 2])` behave.

    *Naman Singh*

*   Fix `exists?`, `any?` and `empty?` with an `offset` and an eager loaded
    collection.

    The offset was applied to the joined rows, so a page after the last record
    could look like it had records:

    ```ruby
    # There are 2 posts with 3 comments each.
    Post.eager_load(:comments).limit(2).offset(2).any? # => false (was true)
    ```

    *Tejas*

*   Dump only the current environment's databases in `bin/rails db:prepare`.

    In development, `db:prepare` also dumped the test database, overwriting the
    development dump when both use the same schema file. It still creates and
    migrates the test database, but no longer dumps it.

    To update a schema file used only by the test environment, run
    `RAILS_ENV=test bin/rails db:migrate`.

    *Yasuo Honda*

*   Fix loading a `has_many :through` when the scope of an association it goes
    through joins the table of its source, and has a condition on that table.

    ```ruby
    class Post < ActiveRecord::Base
      has_many :categorizations
      has_many :categories, through: :categorizations
    end

    class Author < ActiveRecord::Base
      has_many :general_posts, -> {
        joins(:categories).where("categorizations.category_id": 1)
      }, class_name: "Post"
      has_many :general_post_categorizations, through: :general_posts, source: :categorizations
    end

    author.general_post_categorizations
    ```

    The condition was applied to the loaded records too, so this returned only
    the categorizations in the category. It now returns every categorization of
    the general posts, as with `preload` and `eager_load`.

    *Ryuta Kamizono*

*   Fix `eager_load` of a `has_many :through` with conditions on the `through`
    table when the query already joins that table.

    ```ruby
    class Author < ActiveRecord::Base
      has_many :categorizations
      has_many :general_posts, -> { where(categorizations: { category_id: 1 }) },
        through: :categorizations, source: :post
    end

    Author.joins(:categorizations).eager_load(:general_posts)
    ```

    The conditions were applied to the table of `joins`, so an author with a
    post in the category had the posts of the other categories loaded too.

    *Ryuta Kamizono*

*   Keep the `AUTOINCREMENT` sequence when a SQLite table is altered.

    Methods such as `change_column_default` and `remove_column` rebuild the
    table, which lost the sequence, so the ids of deleted records were reused:

    ```ruby
    Post.create!.destroy # id: 1
    change_column_default :posts, :title, "Untitled"
    Post.create!.id # => 2 (was 1)
    ```

    *Victor Studios*

*   Discard deferred association touches when their transaction is rolled back,
    so they cannot overwrite timestamps on a later save, and restore the
    timestamps they had written to the record.

    *Masaki Ozawa*, *Ryuta Kamizono*

*   Support a relation with a `limit` or `offset` as a condition on MySQL and
    MariaDB.

    ```ruby
    Post.where(id: Post.order(:created_at).limit(20))
    ```

    This raised an error, as they do not support `LIMIT` in an `IN` subquery.
    The subquery is now nested in a derived table.

    On MariaDB and MySQL 5.7, such a subquery still cannot refer to a table of
    the outer query.

    *Ryuta Kamizono*

*   Embed a relation with `eager_load` and a `limit` in a condition without
    reading the ids of its records first.

    ```ruby
    Post.where(id: Post.eager_load(:comments).order(:created_at).limit(20))
    ```

    Building this relation ran a query for the ids of the 20 posts, and the
    subquery joined `comments` for nothing. The subquery now has the `limit`
    itself and reads `posts` alone.

    This applies when the subquery selects, orders by and compares with values
    only columns of the model's own table.

    *Ryuta Kamizono*

*   Skip unneeded joins when `eager_load` with a `limit` reads the ids of the
    records.

    ```ruby
    Post.eager_load(:comments).where(author_id: 1).order("posts.created_at DESC").limit(20)
    ```

    This reads the ids of the 20 posts first, and then the posts with their
    comments. The first query joined `comments` too, although it only made the
    database read more rows. It now reads `posts` alone.

    The joins are skipped if the conditions compare columns of the model's own
    table with values, and the order is on such columns. Conditions in SQL
    strings and orders by SQL expressions keep them.

    *Ryuta Kamizono*

*   Apply a `limit` with `eager_load` to records when the order names a column
    of a `has_many` association.

    On PostgreSQL and MySQL, the limit counted each distinct pair of a record
    and an order value, so one record could use it up:

    ```ruby
    # The first post has the three oldest comments.
    Post.eager_load(:comments).order("comments.id").limit(3)
    # Returned only the first post, now returns three posts
    ```

    On SQLite, the limit counted records, but could pick the wrong ones, as with
    `order("comments.id DESC")`.

    A record is now placed by the first of its joined rows, and `limit` and
    `offset` count records.

    This needs a database that supports window functions. In an SQL expression,
    the column has to be qualified with its table: `order("ABS(comments.score)")`
    rather than `order("ABS(score)")`. Other queries are not changed.

    Fixes #44776.

    *Victor Studios*, *Ryuta Kamizono*

*   Keep a serialized Hash as it is in a `store_accessor`.

    A value read through an accessor is the stored value itself now, rather
    than a copy of it with indifferent access, and a write keeps the key form
    the Hash is stored under instead of rebuilding it as an
    `ActiveSupport::HashWithIndifferentAccess`. A `json` or `hstore` column
    already behaves this way.

    ```ruby
    class Record < ActiveRecord::Base
      serialize :settings, coder: YAML
      store_accessor :settings, :color, :nested
    end

    record.settings   # => { nested: { "x" => 1 } }
    record.nested[:x] # => nil, was 1

    record.color = "red"
    record.settings   # => { nested: { "x" => 1 }, color: "red" }
                      # was { "nested" => { "x" => 1 }, "color" => "red" }
    ```

    *Ryuta Kamizono*

*   Dump a nested indifferent Hash in a YAML column too.

    Safe YAML refuses to dump an `ActiveSupport::HashWithIndifferentAccess`, so
    one handed to a `serialize` column is converted to a regular Hash first.
    Only the top one was, and `accepts_nested_attributes_for` and strong
    parameters both hand over a Hash that holds more of them:

    ```ruby
    record.settings = { "nested" => params.permit(:x).to_h }
    record.save! # previously raised Psych::DisallowedClass
    ```

    *Ryuta Kamizono*

*   Use `bigint` for generated references when `primary_key_type` is `bigserial`.

    The generators used `bigserial` for references too. On PostgreSQL, such a
    column has its own sequence, so a row inserted without `author_id` got a
    generated value.

    ```ruby
    # bin/rails generate model Book author:belongs_to --primary-key-type=bigserial

    # Before
    t.belongs_to :author, null: false, foreign_key: true, type: :bigserial

    # After
    t.belongs_to :author, null: false, foreign_key: true, type: :bigint
    ```

    Newly installed Active Storage and Action Text migrations use `bigint` too.

    *Yasuo Honda*

*   Read a `has_many :through` association of a new record from the records it
    was built with.

    A new owner can't load the association from the database, so records built
    through the intermediate association used to be missing until it was saved:

    ```ruby
    class Post < ActiveRecord::Base
      has_many :comments
      has_many :commenters, through: :comments, source: :user
    end

    post = Post.new
    post.comments.build(user: user)
    post.commenters # => [user], previously []
    ```

    Assigning to the association and removing from it take these records into
    account too.

    This applies only when no association in the chain has a scope, since
    conditions can't be checked in memory.

    Fixes #52745.

    *Bindles*, *Ryuta Kamizono*

*   Add `config.active_record.limits_per_record_by_default` to apply a `limit`
    or an `offset` in an association's scope to each record's own associated
    records.

    ```ruby
    class Author < ApplicationRecord
      has_many :top_posts, -> { order(score: :desc).limit(3) }, class_name: "Post"
    end
    ```

    `Author.preload(:top_posts)` read three posts in all, which the first
    authors got. With this enabled it reads three for each author, as the
    `limits_per_record: true` option asks for one association.

    An association leaves itself out of it with `limits_per_record: false`, and
    the attribute is read off the model that declares the association, so a
    model can take it for its own associations alone. The setting is off by
    default, and `config.load_defaults` does not change it.

    *Ryuta Kamizono*

*   Fix `encrypts` in a parent class not adding the attribute to the
    `encrypted_attributes` of subclasses that already encrypt attributes of
    their own.

    *Carlos Daniel Pohlod*

*   Fix `preload` to read back the records of an association whose scope
    selects without the key they are matched to their owners by.

    ```ruby
    class Author < ActiveRecord::Base
      has_many :titles, -> { select(:title) }, class_name: "Post"
    end
    ```

    `Author.preload(:titles)` read the rows, but no record carried the key the
    owners are found by, so every owner saw an empty association.

    The query now reads that key beside the records and keeps it out of them:
    they carry what the `select` named and nothing more. A `select` that names
    an expression is left alone, since it may name the key already.

    *Ryuta Kamizono*

*   Avoid a redundant join when loading a `has_many :through` association
    whose through association's scope joins the source association.

    ```ruby
    class Author < ActiveRecord::Base
      has_many :general_categorizations, -> { joins(:category).where("categories.name": "General") },
        class_name: "Categorization"
      has_many :general_categories, through: :general_categorizations, source: :category
    end
    ```

    `author.general_categories` joined `categories` a second time under an
    alias that nothing read: the chain already reads that table as the `FROM`
    table, and the scope's conditions are qualified with the table name, so
    they are applied to it. It now runs:

    ```sql
    SELECT "categories".* FROM "categories"
    INNER JOIN "categorizations" ON "categories"."id" = "categorizations"."category_id"
    WHERE "categorizations"."author_id" = 1 AND "categories"."name" = 'General'
    ```

    *Ryuta Kamizono*

*   Fix `invalid reference to FROM-clause entry` on PostgreSQL when a through
    association's scope joins the same table as the source association.

    ```ruby
    class Author < ActiveRecord::Base
      has_many :general_categorizations, -> { joins(:category).where("categories.name": "General") },
        class_name: "Categorization"
      has_many :general_categories, through: :general_categorizations, source: :category
    end
    ```

    `joins`, `left_joins` and `eager_load` joined `categories` a second time
    under an alias, while the scope's conditions were still qualified with the
    original table name, which PostgreSQL rejects.

    The scope's join is now reused for the source association, and carries the
    source association's own conditions: its scope, its type condition and the
    default scope of the class it joins.

    *Ryuta Kamizono*

*   Fix structure dumps, structure loads and `bin/rails dbconsole` with
    MariaDB's `mariadb-dump` and `mariadb` when `ssl_mode` is set.

    They failed with `unknown variable 'ssl-mode=...'`, because MariaDB's
    client has no `--ssl-mode`. Rails now passes the TLS options that
    MariaDB's client has instead. `mysqldump` and `mysql` still receive
    `--ssl-mode`.

    Rails passes the same options to MariaDB's client for
    `ssl_mode: required`, `verify_ca` and `verify_identity`. With `required`,
    the client can reject a certificate that MySQL's client accepts, such as
    one a MySQL server generates for itself. The checks MariaDB's client makes
    differ from those of MySQL's client and depend on its version.
    "Configuring a MySQL or MariaDB Database" in the Configuring Rails
    Applications guide lists the differences and how to make Rails run MySQL's
    client instead.

    *Yasuo Honda*

*   Add `config.active_record.association_scope_keeps_source_type_condition`
    to always apply the `source_type:` condition of a `has_many :through`
    association, and deprecate removing it in the association scope.

    `source_type:` adds a condition on the type of the polymorphic source,
    which the association scope could remove with `unscope` or replace with
    `rewhere` when loading the association, but not when preloading, joining
    or eager loading it. The association then loaded the records whose id
    matches the id of a tagged record of another type.

    ```ruby
    class Tag < ActiveRecord::Base
      has_many :taggings
      has_many :posts, -> { unscope(where: "taggings.taggable_type") },
        through: :taggings, source: :taggable, source_type: "Post"
    end

    tag.posts
    # Before: ... WHERE "taggings"."tag_id" = ?
    # After:  ... WHERE "taggings"."tag_id" = ? AND "taggings"."taggable_type" = ?
    ```

    When enabled (the default for new applications), the condition is always
    applied. Otherwise the old behavior is kept with a deprecation warning,
    and in Rails 8.3 it will always be applied. Narrowing the condition to, or
    widening it over, types whose records are in the same table, e.g.
    `rewhere(taggable_type: ["Post", "NamedPost"])`, is not deprecated. To
    load records of other types, declare one association per `source_type:`.

    *Ryuta Kamizono*

*   Fix the connection pool reaper skipping activated pools that have no
    connections.

    A pool with `min_connections` set that was activated but empty, such as
    right after calling `ActiveRecord::Base.connection_pool.activate`, was not
    filled in the background until something checked out a connection.

    An error raised while creating those connections is now reported to
    `Rails.error` instead of stopping the maintenance of every pool.

    *Rafael Mendonça França*

*   Don't decrement the counter cache of a record removed from a
    `has_many :through` association when no join record was deleted.

    ```ruby
    author = Author.new
    author.categories << category
    author.categories = [] # used to decrement category.categorizations_count
    ```

    *Ryuta Kamizono*

*   Fix `has_many :through` copying array `where` values from the through scope into new join records.

    Fixes #50645.

    *Bindles*

*   Fix `limit` and `offset` with an eager loaded collection on models with a
    composite primary key.

    The limited keys were matched column by column, which also matched other
    combinations of their values:

    ```ruby
    # Primary key: [:shop_id, :number]
    Order.eager_load(:line_items).limit(4).delete_all
    # Before: could delete more than 4 orders.
    # After: deletes 4 orders.
    ```

    *Andy Wang*

*   Fix a YAML serialized column raising `Psych::DisallowedClass` when it is
    assigned an `ActiveSupport::HashWithIndifferentAccess`.

    `accepts_nested_attributes_for` and strong parameters both hand the
    attribute an indifferent hash, which the safe coder refuses to dump. It is
    dumped as a regular Hash now, unless `HashWithIndifferentAccess` is among
    the column's permitted classes.

    Fixes #46684.

    *Bindles*

*   Update `updated_at` in memory when `increment!` runs with `touch: true`.

    Fixes #44479.

    *Bindles*

*   Fix PostgreSQL migrations ignoring the `precision` option for `timestamptz`
    columns.

    ```ruby
    t.timestamptz :published_at, precision: 3
    # Before: "published_at" timestamptz
    # After:  "published_at" timestamptz(3)
    ```

    Loading `schema.rb` also lost the precision of existing columns. A precision
    out of the range from 0 to 6 now raises `ArgumentError`, as it does for
    `datetime` and `timestamp` columns.

    *Kuba Suder*

*   Include the schema name of the table when dumping `NOT VALID` or
    `NOT ENFORCED` check constraints of multiple PostgreSQL schemas.

    ```ruby
    # Before
    create_table "test_schema.products", force: :cascade do |t|
      # ...
    end

    add_check_constraint "products", "price > 0", name: "price_check", validate: false

    # After
    add_check_constraint "test_schema.products", "price > 0", name: "price_check", validate: false
    ```

    Previously, loading the schema could fail or add the constraint to a table
    with the same name in another schema.

    *Yasuo Honda*

*   Fix a deadlock between the connection pool reaper and removing a pool.

    When a pool was removed, replaced or disconnected with
    `ActiveRecord.disconnect_all!` while the reaper opened that pool's first
    connection, both threads waited for each other forever.

    *Rafael Mendonça França*

*   Keep `schema_migrations` and `ar_internal_metadata` when truncating all
    tables on PostgreSQL with a schema in `table_name_prefix`.

    With `table_name_prefix = "my_schema."`, `db:truncate_all` and the reset of
    parallel test databases could empty both tables.

    *Yasuo Honda*

*   Match several tuples in `where` with a list of rows on MySQL and SQLite.

    ```ruby
    Article.where([:author_id, :id] => [[15, 1], [15, 2]])
    # Before: WHERE (author_id = 15 AND id = 1 OR author_id = 15 AND id = 2)
    # After:  WHERE ((author_id, id) IN ((15, 1), (15, 2)))
    ```

    This is much faster on MySQL with thousands of tuples, and no longer raises
    "Expression tree is too large" on SQLite with more than about 1,000. MySQL
    also gets `id IN (1, 2)`, so that it can use an index on either column.

    Tuples with `nil` or a range are still matched one by one, as are tuples
    with a `time` column on MySQL. PostgreSQL keeps using `OR`, and so do
    adapters outside of Rails unless their Arel visitor inherits from the MySQL
    or SQLite one.

    *Ryuta Kamizono*

*   Fix joining an association after a join on `Arel::SelectManager#lateral` with
    a name.

    `joins` with an association, or `includes` with a reference to another
    table, raised `NoMethodError` when the relation also had such a join:

    ```ruby
    latest = Comment.where("comments.post_id = posts.id").order(id: :desc).limit(1).arel.lateral("latest")
    on = Arel::Nodes::On.new(Arel::Nodes::True.new)

    Post.joins(Arel::Nodes::OuterJoin.new(latest, on)).joins(:comments)
    ```

    Fixes #38618.

    *Rafael Mendonça França*

*   Fix joining an association after a join on an aliased Arel function.

    Since Rails 8.1, `joins` with an association, or `includes` with a reference
    to another table, raised `NoMethodError` when the relation also had such a
    join:

    ```ruby
    series = Arel::Nodes::NamedFunction.new("generate_series", [1, 3]).as("series")
    on = Arel::Nodes::On.new(Arel.sql("1 = 1"))

    Post.joins(Arel::Nodes::InnerJoin.new(series, on)).joins(:comments)
    ```

    *Rafael Mendonça França*

*   Fix `NoMethodError` when `includes` is used with `joins` on an association
    whose scope has a string join and a condition on the joined table.

    ```ruby
    class User < ApplicationRecord
      has_one :profile
      has_many :comments_on_published_posts, -> {
        joins("JOIN posts ON posts.id = comments.post_id").where(posts: { published: true })
      }, class_name: "Comment"
    end

    User.includes(:profile).joins(:comments_on_published_posts).where(profiles: { id: 1 })
    # => undefined method 'scan' for an instance of Arel::Nodes::And
    ```

    Fixes #56835.

    *Rafael Mendonça França*

*   Drop a thread's lease on a borrowed connection that is no longer pinned.

    With transactional tests, threads share the pinned connection. A thread
    that was still working when the test ended, such as an Active Job `:async`
    worker, kept its lease on that connection after it went back to the pool.
    It could then run queries on a connection another thread had checked out,
    and raise `Cannot expire connection` when it released it. The lease is now
    dropped when the thread looks it up after the connection was unpinned,
    unless the connection has been pinned again.

    *Tong-bit-art*

*   Don't check out a connection in `cache_version`.

    On SQLite, `cache_version` and `cache_key` checked out a connection only to
    read its default timezone. They raised `ActiveRecord::ConnectionTimeoutError`
    when all the connections of the pool were in use, even for a loaded record.

    *Marcello Costagliola*

*   Include connection pool identity and state in `ConnectionTimeoutError`
    messages.

    When a checkout times out, the message now ends with the environment,
    database configuration name, role and shard of the pool, and its `stat`
    values. The `primary` name and the `default` shard are left out.

    *Andrei Makarov*

*   Fix `dup` of a new record marking attributes that were never assigned as
    coming from the user.

    Saving the duplicate inserted `NULL` in columns with a default function,
    instead of letting the database fill them in.

    ```ruby
    # t.datetime :published_at, default: -> { "CURRENT_TIMESTAMP" }
    post = Post.new(title: "Hello").dup
    post.published_at_came_from_user? # => false
    post.save!
    post.reload.published_at # => the current time, was nil
    ```

    Fixes #50971.

    *Bindles*, *Rafael Mendonça França*

*   Fix `DateTime` binds losing their offset with `mysql2` prepared statements.

    A `DateTime` given to a SQL fragment was sent with its own date and time
    fields, without being converted to `ActiveRecord.default_timezone`, so the
    query could silently match the wrong rows. The same happened to a `Time`
    with an explicit offset when `default_timezone` is `:local`.

    ```ruby
    datetime = DateTime.new(2024, 1, 1, 12, 0, 0, "+03:00")
    Post.where("published_at = ?", datetime) # now looks for 09:00:00 UTC
    ```

    *Rafael Mendonça França*

*   Fix `foreign_key_exists?` and `remove_foreign_key` on PostgreSQL when the
    target table is schema qualified and its schema is on the `search_path`.

    Previously, rolling back this migration raised `ArgumentError` when `test`
    was on the `search_path`:

    ```ruby
    add_reference :orders, :user, foreign_key: { to_table: "test.users" }
    ```

    Fixes #52888.

    *Tobias Egli*

*   Fix the first query after a column is added or removed raising with `mysql2`
    prepared statements.

    A cached `SELECT *` raised `ActiveRecord::StatementInvalid` when the table's
    columns had changed. The statement is now prepared again and the query
    retried, when Active Record knows it is safe to run twice.

    *Rafael Mendonça França*

*   Raise an `ArgumentError` when `statement_limit` is less than `1` and
    prepared statements are enabled.

    The first query that cached a statement used to raise a `NoMethodError`. To
    disable prepared statements, set `prepared_statements: false`.

    *Rafael Mendonça França*

*   Fix `has_many :through` and `has_one :through` associations keeping the first
    value of a default scope that changes between loads.

    The association reader looked for a default scope only on the target model
    and on the model that defines the source association. It missed one on any
    other model that the association goes through, such as in a nested
    `:through`, or on a subclass of the model that defines the source
    association:

    ```ruby
    class Author < ActiveRecord::Base
      has_many :posts
      has_many :comments, through: :posts
      has_many :likes, through: :comments
    end

    class Post < ActiveRecord::Base
      default_scope { where(blog_id: Current.blog) }
    end

    Current.blog = 1
    author.likes.to_a # => likes on posts of blog 1

    Current.blog = 2
    author.reload.likes.to_a
    # Before: likes on posts of blog 1
    # After:  likes on posts of blog 2
    ```

    *Rafael Mendonça França*

*   Respect `validate: false` when an association is declared again.

    ```ruby
    class Firm < ActiveRecord::Base
      has_many :projects
    end

    class Agency < Firm
      has_many :projects, foreign_key: :firm_id, validate: false
    end

    agency.projects.build # an invalid project
    agency.valid?
    # Before: false, because the validation added by Firm still ran.
    # After: true.
    ```

    *Rafael Mendonça França*

*   Keep saving nested attributes when a subclass redeclares the association.

    ```ruby
    class Firm < ActiveRecord::Base
      has_many :projects
      accepts_nested_attributes_for :projects
    end

    class Agency < Firm
      has_many :projects, -> { order(:name) }, foreign_key: :firm_id
    end

    agency.update(projects_attributes: [{ id: project.id, name: "New name" }])
    # Before: returned true without updating the project.
    # After: updates the project.
    ```

    *Rafael Mendonça França*

*   Apply `scoping(all_queries: true)` to an association loaded inside a named scope.

    ```ruby
    class Post < ActiveRecord::Base
      scope :written_by, ->(author) { where(id: author.posts.map(&:id)) }
    end

    Post.where(blog_id: 1).scoping(all_queries: true) do
      Post.written_by(author)
    end
    # Before: author.posts loaded the posts of every blog.
    # After: author.posts loads only the posts of blog 1.
    ```

    *Bruno Costanzo*

*   Fix batching over a loaded relation when `cursor:` has an aliased attribute.

    The alias was left out when the loaded records were filtered and sorted, so
    `start:` and `finish:` were compared with the wrong columns.

    ```ruby
    class Post < ActiveRecord::Base
      alias_attribute :rank, :position
    end

    Post.all.load.find_each(cursor: [:rank, :id], start: [3, 1]) { |post| post.publish }
    # Before: compared `id` with 3, and visited the posts by id.
    # After: starts at position 3, and visits the posts by position and id.
    ```

    *Rafael Mendonça França*, *Ali Romman*

*   Deprecate `ActiveRecord::ConnectionAdapters::PostgreSQLAdapter.create_unlogged_tables`.

    To create unlogged tables, pass `unlogged: true` to `create_table` instead:

    ```ruby
    create_table :import_rows, unlogged: true do |t|
      t.jsonb :payload
    end
    ```

    Setting `create_unlogged_tables` now emits a deprecation warning, whatever
    the value.

    Applications that set it to `true` only to make tests faster can set
    `synchronous_commit` to `off` through `variables` in the `test` environment
    of `config/database.yml`. Use it only for the test database: if the
    database server crashes, transactions that were reported as committed can
    be lost.

    *Yasuo Honda*

*   Add the missing dirty tracking methods to store accessors.

    `store_accessor` now also generates `will_save_change_to_key?`,
    `key_change_to_be_saved`, `key_in_database`, `key_previously_changed?`,
    `key_previous_change`, `key_previously_was` and `restore_key!`, and
    `key_changed?` and `saved_change_to_key?` accept `from:` and `to:`.

    ```ruby
    user = User.create!(color: "black")
    user.color = "red"
    user.color_change_to_be_saved # => ["black", "red"]
    ```

    *Rafael Mendonça França*

*   Apply `normalizes` to store accessors.

    A store key takes `normalizes` the way an attribute does, as long as the
    accessor is declared first. The normalization runs when the accessor is
    written, and not on a value read from the database or mutated in place.

    ```ruby
    class User < ActiveRecord::Base
      store :settings, accessors: [:email]

      normalizes :email, with: ->(email) { email.strip.downcase }
    end

    user = User.new(email: " CRUISE-CONTROL@EXAMPLE.COM\n")
    user.email # => "cruise-control@example.com"
    ```

    An accessor whose name would replace a method Active Record defines, such
    as `save`, now raises `ActiveRecord::DangerousAttributeError` instead of
    overriding it.

    `encrypts` on a store key now raises
    `ActiveRecord::Encryption::Errors::Configuration` when the schema loads.
    An accessor is written into the store column before serialization, so the
    value went in unencrypted while `type_for_attribute` reported it as
    encrypted. Encrypt the store column itself instead.

    *Ryuta Kamizono*

*   Reject `normalizes` on a delegated JSON key that shadows a column.

    When a `has_delegated_json` key goes by the name of a column, a
    `normalizes` for that name applied to the key and left the column
    unnormalized, in `write_attribute` and in a query. It now raises
    `ActiveRecord::ConfigurationError` when the schema loads. A key that
    shadows an `attribute` the model declares is unchanged.

    *Ryuta Kamizono*

*   Allow creating individual unlogged tables on PostgreSQL.

    `create_table` now accepts an `unlogged:` option, so specific tables (such
    as import staging tables or caches) can be unlogged in any environment,
    not just when `create_unlogged_tables` is enabled globally:

    ```ruby
    create_table :import_rows, unlogged: true do |t|
      t.jsonb :payload
    end
    ```

    Unlogged tables are dumped to `schema.rb` with `unlogged: true`, unless
    `create_unlogged_tables` is enabled.

    *Bart de Water*

*   Fix `find_each` and `find_in_batches` skipping records when eager loading
    matches several rows per record.

    ```ruby
    class User < ActiveRecord::Base
      has_one :profile
    end

    User.eager_load(:profile).find_each { |user| user.sync }
    # Before: stopped at the first batch with a user who has two profiles.
    # After: visits every user.
    ```

    *Andy Wang*

*   Add a `limits_per_record` option to apply an association scope's
    `limit`/`offset` to each record's own associated records.

    ```ruby
    class Author < ApplicationRecord
      has_many :top_posts, -> { order(score: :desc).limit(3) },
        class_name: "Post", limits_per_record: true
    end
    ```

    `preload` applied the `LIMIT` to one batched `IN` query covering every
    owner, so at most that many rows came back in total and most owners ended
    up with an incomplete or empty target, while `eager_load` dropped the
    `limit`, the `offset` and the scope's `order` from its `LEFT OUTER JOIN`
    and returned every associated record. The two disagreed about the same
    association, and `includes` picked between them on its own.

    With the option both run the scope once per owner with a `LATERAL`
    subquery, on adapters that support one (PostgreSQL, MySQL 8.0.14+), and
    elsewhere number each owner's rows with a window function and keep the
    ones the `limit` picks. A `has_many :through` association takes the
    option too, where the scope runs across the whole chain, correlated to
    the owner, and so does a `has_one`, where an `order` of its own picks the
    record it reads, as a `limit` of one or an `offset` does. A chain reaches
    no further than the records the link the owner is read by picks for it,
    be that the one record a `has_one` reads or the ones its own `limit`
    keeps, and its source association picks the records it reads for each
    record in between. Where the scope has none of these, or the `limit`
    belongs to a link or a source further in than those, it goes on being
    ignored, and the log says so once.

    *Ryuta Kamizono*

*   Fix `save` and `save!` to roll back when a new record of a `has_one` or
    `belongs_to` association without `:autosave` fails after being inserted.

    ```ruby
    class Supplier < ActiveRecord::Base
      has_one :account
    end

    class Account < ActiveRecord::Base
      after_create { raise ActiveRecord::RecordInvalid }
    end

    Supplier.create!(account: Account.new)
    # Before: both records were saved and the exception was ignored.
    # After: raises `ActiveRecord::RecordInvalid` and saves neither.
    ```

    A record that fails before being inserted, for example because it is
    invalid, is still skipped without failing the owner.

    Fixes #48908.

    *Bindles*, *Ryuta Kamizono*

*   Store the names of the values of an enum declared with an Array on a
    string, text or database enum column, instead of their positions.

    ```ruby
    class Book < ActiveRecord::Base
      enum :cover, [:hard, :soft] # `cover` is a string column
    end

    Book.create!(cover: :soft)
    # Before: stores "1", which reads back as `nil`
    # After:  stores "soft"
    ```

    Integer and other columns keep storing positions. The mapping is resolved
    when the schema loads, so declaring the enum doesn't query the database.

    Enabled by `config.active_record.enum_array_uses_column_type`, the default
    for new applications. Otherwise these enums store positions as before,
    with a deprecation warning.

    Fixes #52604.

    *Felipe Felix*, *Lázaro Nixon*, *Rafael Mendonça França*

*   Don't mark an encrypted serialized attribute as changed when reading a
    `NULL` column returns the serializer's default value.

    *Chris Oliver*

*   Match `NULL` rows when a value in an array condition normalizes to `nil`.

    With `normalizes :name, with: ->(name) { name.presence }`,
    `where(name: ["", "Alice"])` now finds records whose name is `NULL`
    as well as those named Alice.

    *Andy Wang*

*   Clear the previous `has_one` inverse when a `belongs_to` association is
    changed to another record.

    Previously the old owner kept returning the record from its `has_one`
    association, as only assigning `nil` cleared the inverse:

    ```ruby
    jimmy = Author.create!(name: "Jimmy Tolkien")
    david = Author.create!(name: "DHH")
    post = jimmy.create_post!(title: "The silly medallion", body: "")

    post.update!(author: david)
    jimmy.post # => nil (was post)
    ```

    Fixes #43096.

    *Jacopo Beschi*, *Ryuta Kamizono*

*   Read a `has_one :through` association of a new record from the records it
    was built with.

    A new owner can't load the association from the database, so it used to
    return `nil` even when the through record and its target were assigned:

    ```ruby
    class Member < ActiveRecord::Base
      has_one :current_membership
      has_one :club, through: :current_membership
    end

    club = Club.new
    member = Member.new(current_membership: CurrentMembership.new(club: club))
    member.club # => club, previously nil
    ```

    This applies only when no association in the chain has a scope, since
    conditions can't be checked in memory.

    Fixes #42387.

    *Jacopo Beschi*, *Ryuta Kamizono*

*   `bin/rails dbconsole` looks for `mariadb` before `mysql`, and no longer
    looks for `mysql5`.

    The structure dump and load already look for `mariadb-dump` and `mariadb`
    before `mysqldump` and `mysql`. With `sslca` and no `ssl_mode`, `mariadb`
    10.6 and 10.11 connect in plaintext to a server that offers no TLS, and
    with `port` and `host: localhost`, `mariadb` connects over TCP where `mysql`
    uses the Unix socket. To look for `mysql` first, set every
    database system in `config.active_record.database_cli`, which replaces the
    whole default:

    ```ruby
    config.active_record.database_cli = { postgresql: "psql", mysql: %w[mysql mariadb], sqlite: "sqlite3" }
    ```

    *Ryuta Kamizono*, *Yasuo Honda*

*   Raise `ActiveRecord::RecordInvalid` from `save!` when an autosaved `has_one`
    association fails to save.

    `save!` used to return `nil` without raising when the associated record
    was not saved, for example because one of its callbacks threw `:abort`:

    ```ruby
    class Supplier < ActiveRecord::Base
      has_one :account, autosave: true
    end

    class Account < ActiveRecord::Base
      before_save { throw(:abort) }
    end

    supplier = Supplier.new
    supplier.build_account
    supplier.save! # => nil
    ```

    It now raises `ActiveRecord::RecordInvalid` for the owner, as an autosaved
    `has_many` association already does. `save` still returns `false`.

    Fixes #36833, #48633.

    *Kazuma Watanabe*, *Takayuki Nakata*

*   Fix `becomes` to read and write attributes with the types of the new class.

    The record returned by `becomes` shares its attributes with the original
    one, and kept the original class's attribute types, so a type declared only
    in the new class was ignored when saving:

    ```ruby
    class EncryptedUser < ActiveRecord::Base
      self.table_name = "users"
      encrypts :email
    end

    user.becomes(EncryptedUser).update!(email: "david@example.com")
    # The email was saved in plain text.
    ```

    Attributes whose type differs between the two classes are now cast and
    serialized with the new class's types, while still shared with the
    original record. So reading an attribute the new class encrypts, but that
    is not encrypted yet, needs `support_unencrypted_data`, as it does on a
    record of the new class.

    Fixes #49009.

    *Ryuta Kamizono*

*   Allow `where.associated` and `where.missing` to take a block, which narrows
    the subquery they match the association with.

    ```ruby
    Post.where.associated(:comments) { where(approved: true) }
    # SELECT "posts".* FROM "posts"
    # WHERE EXISTS (
    #   SELECT 1 FROM "comments"
    #   WHERE "comments"."post_id" = "posts"."id" AND "comments"."approved" = TRUE
    # )
    ```

    The block is evaluated on a relation of the associated model, so a scope of
    its own can be called in it.

    This is how conditions on the association are written when
    `config.active_record.where_association_uses_subquery` leaves it unjoined,
    and it replaces merging a scope of the associated model. A block matches
    the association with the subquery whether that config is enabled or not,
    since a condition it holds cannot be expressed as a join.

    *Ryuta Kamizono*

*   Fix `pluck` and `pick` of an aggregate with `includes` and `limit`.

    With `includes` and `limit`, they first queried the ids of the records the
    limit picked, and returned no row at all when there were none, though an
    aggregate always returns one:

    ```ruby
    Schedule.includes(:user).joins(:user).limit(1).pluck(Arel.sql("MAX(updated_at), COUNT(*)"))
    # => [] (was), [[nil, 0]] (now)
    ```

    An aggregate now reads the joined rows directly, as it does without `limit`.

    Fixes #55582.

    *Joshua Young*, *Ryuta Kamizono*

*   Fix `where.associated` and `where.missing` to read the join they added.

    Both name that join with a hash key, and the key is also the name the join
    is aliased to. It stopped naming the join as soon as something else already
    held that table, and the condition read another one:

    ```ruby
    # A post that has a comment, but no special comment, was left out.
    Post.left_joins(:comments).where.missing(:special_comments)
    ```

    An association named after the model's own table was read the same way.

    Fixes #57631.

    *Sampo Kuokkanen*, *Ryuta Kamizono*

*   Fix tuple `where` conditions on a joined table.

    ```ruby
    Comment.joins(:post).where(post: { [:id, :title] => [[1, "Welcome"]] })
    ```

    Previously the tuple key was stringified and treated as a single column name.

    Fixes #58013.

    *Irvan Eksa Mahendra*

*   Fix a record duplicated during its original's autosave skipping that association.

    `dup` copied the guard that the autosave callbacks use to avoid cycles,
    so saving the copy silently skipped the association the original was
    autosaving at the moment, and its records were never inserted.

    *Anton Hetmanov*

*   Use prepared statements for more queries.

    Any SQL literal in a query used to disable prepared statements for the
    whole query. Column aliases, the `*` in `COUNT(*)`, and the other fixed
    SQL that Rails builds itself no longer do, so queries built by
    `eager_load`, `count`, `exists?`, `lock`, an emulated `distinct_on`, and
    `where.associated` with `where_association_uses_subquery` can be prepared.

    *Quentin de Metz*, *Ryuta Kamizono*

*   Apply `normalizes ..., apply_to_nil: true` when querying with `nil`.

    `where(attr: nil)` always emitted `IS NULL`, even when the normalizer
    turns `nil` into a non-nil value such as `""`. The query now uses that
    normalized value, so `where(attr: nil)` and `where(attr: [nil])` match
    `where(attr: "")`, and `where.not(attr: nil)` matches `where.not(attr: "")`.
    A normalizer that maps blank values to `nil` still queries with `IS NULL`.

    *Said Kaldybaev*

*   Fix generated columns not being refreshed after updating a record with
    optimistic locking.

    On adapters that support `UPDATE ... RETURNING` (PostgreSQL), models with
    optimistic locking enabled now refresh generated columns after `update`,
    like models without optimistic locking already do.

    *Kengo Johira*

*   Fix `belongs_to` with `dependent: :destroy` not destroying the associated
    record when the association was read before the foreign key was set.

    ```ruby
    author.author_address # => nil
    author.update!(author_address_id: address.id)
    author.destroy
    # Before: the address is kept
    # After: the address is destroyed
    ```

    *Tobias Vetter*

*   Check for protected environments in every database targeted by `db:drop`,
    `db:purge`, and `db:schema:load` before modifying any of them.

    Previously, running `db:drop` in development also dropped the configured
    test databases without checking whether they were protected.

    *Rafael Mendonça França*

*   Begin the transactional test transaction on each connection's first query.

    Transactional tests no longer send `BEGIN` and `ROLLBACK` to a database the
    test never queries. In applications with several databases, a test that
    uses one of them no longer pays for a transaction on each of the others.

    The test transaction's `BEGIN` and `ROLLBACK` send no `sql.active_record`
    or transaction notifications: query subscribers in a test see only the
    test's own queries, and the test log no longer shows them.

    Tests with `lock_threads` disabled, and connections behind a Ractor proxy,
    still begin the transaction eagerly, since another thread or Ractor could
    query the pinned connection before it.

    *Miles McGuire*

*   Avoid unnecessary eager loading when ordering by a schema-qualified column.

    When a single `order` term names a column on the model's own table, `includes` no longer
    adds a join just because the table name is schema-qualified. This works with quoted and
    unquoted identifiers. The behavior of comma-separated order strings is unchanged.

    *Jacopo Beschi*

*   Add a `key_transform` option to `store` and `store_accessor`.

    A store whose keys are camelCase, or otherwise not spelled the way the
    accessors are, had no declarative way to say so. Pass `key_transform`
    anything answering `call` and the key of every accessor the declaration
    names is passed through it:

    ```ruby
    class Song < ActiveRecord::Base
      store :settings, accessors: [:volume_adjustment], coder: JSON,
        key_transform: ->(key) { key.camelize(:lower) }
    end

    Song.new(volume_adjustment: 5).settings # => { "volumeAdjustment" => 5 }
    ```

    This replaces overriding `read_store_attribute` and
    `write_store_attribute` for the same purpose, which left the generated
    dirty tracking methods looking up the untransformed key.
    `volume_adjustment_changed?` now works.

    *Ryuta Kamizono*

*   Respect the executor deadline when acquiring connections and running queries.

    Connection checkout waits no longer than what remains of `ActiveSupport.deadline`,
    and `ActiveRecord::DeadlineExceededError` is raised once it is past. It is rendered
    as `503 Service Unavailable`.

    The Trilogy adapter also shortens its connect and query timeouts to fit in the
    deadline. The other adapters only check it before sending a query, which we
    intend to improve as their drivers gain the ability to adjust timeouts dynamically.

    Once the deadline is exceeded, the connection is discarded, and its open
    transactions are rolled back by the database.

    *Jean Boussier*

*   Stop `update_all` from mutating the attributes hash when optimistic locking is enabled.

    Frozen hashes no longer raise `FrozenError`, and the same hash can be reused across models.

    *Daniele Pestilli*

*   Fix the PostgreSQL adapter raising `NoMethodError: undefined method 'add_coder'`
    when it reconnects after `ActiveRecord.default_timezone` changed.

    *Miles McGuire*

*   Share the compiled code of generated attribute methods across models by
    the attribute's position in the model.

    Readers, writers, dirty tracking methods such as `title_was`, `title?`,
    `title_before_type_cast` and the other generated attribute methods are
    compiled once per position instead of once per attribute name, which saves
    memory in applications with many distinct column names.

    Backtraces and profiles name these methods after their position:
    `Post::GeneratedAttributeMethods#_slot_2_was` instead of `body_was`,
    `_slot_2=` instead of `body=` for writers, and `_read_attribute_2` instead
    of `body` for readers. `Method#original_name` returns that name too.

    Copies made with Ruby's `alias_method` or
    `define_method(name, instance_method(...))` keep using the position in
    the model they were copied from, so on a subclass with its own table, or
    after `reset_column_information`, they can read or write another
    attribute. To wrap an attribute, override it and call `super`, or use
    `alias_attribute`.

    *Richard Desmarais*

*   Keep encryption on an attribute whose type is declared after `encrypts`.

    `attribute :name, :string` after `encrypts :name` replaced the encrypted
    type, so the attribute was stored in plaintext. The new type now goes
    under the encryption, the way a later `serialize` or `enum` already does.

    *Rafael Mendonça França*

*   Add `ActiveRecord::Tasks::DatabaseTasks.mysql_structure_client` to choose the
    command-line client for MySQL structure dumps and loads: `:mysql` runs
    `mysqldump` and `mysql`, `:mariadb` runs `mariadb-dump` and `mariadb`.

    ```ruby
    ActiveRecord::Tasks::DatabaseTasks.mysql_structure_client = :mysql
    ```

    *Yasuo Honda*

*   Add `config.active_record.association_scope_keeps_sti_type_condition` to
    always apply the STI type conditions of associations, and deprecate
    removing them in the association scope.

    The type condition that makes an association of an STI subclass load only
    the subclass's records can be removed by `unscope(where: :type)` or
    `rewhere` in the association scope when loading and preloading the
    association, but not when joining and eager loading it. The association
    then loads records of other classes as the subclass, or raises
    `ActiveRecord::SubclassNotFound`, and `count`, `update_all`, and
    `delete_all` work on records of other classes. The same goes for the type
    conditions of the classes a `has_many :through` association loads through.

    ```ruby
    class Post < ActiveRecord::Base
      has_many :all_comments, -> { unscope(where: :type) }, class_name: "SpecialComment"
    end

    post.all_comments.count
    # Before: counts all comments of the post
    # After:  counts the `SpecialComment` comments of the post
    ```

    When enabled (the default for new applications), the type conditions are
    always applied. Otherwise the association scope can remove them as before,
    with a deprecation warning, and in Rails 8.3 they will always be applied.
    Narrowing them to some of the class's own subclasses, e.g.
    `rewhere(type: "SubClass")`, is not deprecated. To load records of other
    classes, use the base class instead:

    ```ruby
    class Post < ActiveRecord::Base
      has_many :all_comments, class_name: "Comment"
    end
    ```

    *Ryuta Kamizono*

*   Keep a transaction block in its transaction when a
    `start_transaction.active_record` subscriber runs a statement while a
    reconnect restores the transaction.

    If the subscriber wrote and the restore then lost the connection again,
    the retried reconnect returned with no transaction open, and the rest of
    the block was committed statement by statement. The reconnect now raises
    and keeps the transactions, as in any transaction that already sent
    queries. On MySQL, if the subscriber rescued an error that rolled the
    transaction back, the statement that reconnected was still sent and
    committed by itself; it now raises `ActiveRecord::TransactionAborted`.
    If the subscriber lost the connection and rescued the error, `verify!`
    no longer marks the connection verified, so the next commit reconnects
    before it releases its savepoint.

    *Rafael Mendonça França*

*   Fix a deadlock in transactional tests when an asynchronous query is read
    inside a `transaction` block while the async executor is starting it.

    The executor now takes the connection's lock before the query's own lock,
    the same order the reading thread uses.

    *Rafael Mendonça França*

*   Fix a pinned connection staying connected when an interrupt such as
    `Timeout.timeout` or `Thread#raise` lands while it is thrown away.

    A connection pinned to a thread, as in transactional tests, is locked with
    a monitor that let an interrupt into its block even when the caller had
    masked interrupts. `throw_away!` could then remove the connection from the
    pool and be interrupted before closing it, leaving it open.

    *Rafael Mendonça França*

*   Use `mariadb-dump` and `mariadb` for MySQL structure dumps and loads when
    they are on the `PATH`, falling back to `mysqldump` and `mysql`.

    MariaDB 11 deprecates the old names and prints a warning on every run, and
    the official `mariadb` Docker image no longer ships them.

    Fixes #58516.

    *Lazizbek Ergashev*, *Yashaswi Kumar*

*   Fix `explain(:generic_plan)` returning a custom plan on PostgreSQL 16+.

    With prepared statements enabled, `explain(:generic_plan)` now
    returns a generic plan that is independent of the supplied bind
    values.

    *Esteve Castells*

*   Raise `ActiveRecord::ActiveRecordError` when a thread or fiber uses a
    connection while the thread or fiber that has it checked out is using it.

    A connection must only be used by its owner, but nothing enforced it:
    another thread could send queries into the owner's transaction, or
    reconnect the connection under it, and the failures surfaced later as
    unrelated errors (a `nil` type map, `IOError`, a rolled-back row that
    stayed committed). The error names both threads; its backtrace points at
    the code still holding a connection it doesn't own, for example a
    reference kept after `clear_active_connections!` or `release_connection`.

    Connections pinned by transactional tests are unaffected: with
    `lock_threads` they still wait for each other, and without it they are
    shared as before.

    *Rafael Mendonça França*

*   On MySQL, raise `ActiveRecord::TransactionAborted` for statements, nested
    transactions and commits in a transaction the database already rolled
    back, for example after a rescued deadlock. Before, they ran outside the
    transaction and were committed.

    `TransactionAborted` is a `TransactionRollbackError`. Retry code that
    matches only `Deadlocked` should match `TransactionRollbackError`.

    Releasing a MySQL advisory lock in such a transaction now raises and
    leaves the lock held, so release it outside the transaction block.
    `ActiveRecord.after_all_transactions_commit` drops its block in such a
    transaction instead of running it at once, so a job enqueued there with
    `enqueue_after_transaction_commit` isn't enqueued.

    The statement that began a transaction also raises when a
    `start_transaction.active_record` subscriber rescued such an error, and
    the `transaction.active_record` event of a nested transaction that
    restarts its parent finishes after the restart, so that a query from its
    subscriber runs in the new transaction. That subscriber now sees the
    restarted parent as the current transaction, so its records are committed
    or rolled back with the parent.

    *Pete Kinnecom*, *Rafael Mendonça França*, *William T. Nelson*

*   Fix a deadlock, or a raise, when a connection is unpinned while another
    thread disconnects or clears the pool.

    When `unpin_connection!` (as at the end of a transactional test) ran while
    `disconnect`, `disconnect!`, `clear_reloadable_connections` or
    `clear_reloadable_connections!` held the pool in another thread, the two
    threads could wait for each other with no timeout, or the unpin raised
    "Cannot expire connection, it is not currently leased". A group action now
    holds the pool's lock until it is done, and the unpin waits for it.

    *Rafael Mendonça França*

*   Wake a checkout waiting on a full pool when `remove` makes room while a
    connection is under background maintenance.

    Such a checkout could wait out its whole `checkout_timeout` if that
    maintenance stalled, although the pool had room for a new connection.

    *Rafael Mendonça França*

*   Open a new connection instead of waiting for one whose background maintenance stalled.

    A checkout no longer waits for a reaper preconnect or keepalive that has
    run longer than `checkout_timeout` when the pool has room for another connection.

    *Matheus Dutra Lima*

*   Omit nil-valued session variables from `PGOPTIONS` in PostgreSQL `dbconsole`.

    Previously, a variable configured with a `nil` value (for example,
    `variables: { statement_timeout: nil }`) was passed to `psql` as an empty
    startup option (`-c statement_timeout=`), which connection poolers such as
    PgBouncer can reject. Nil-valued variables are now skipped, matching how
    regular connections handle them in `configure_connection`.

    *Azmi Muwahid*

*   Don't send the `COMMIT` or `RELEASE SAVEPOINT` of a transaction block that
    rescued a failed reconnect to a connection without its transaction.

    When a retryable query lost the connection inside a clean transaction and
    no reconnect succeeded, a block that rescued the error and returned sent
    its `COMMIT` or `RELEASE SAVEPOINT` to a new connection that never got the
    matching `BEGIN` or `SAVEPOINT`, and raised `ActiveRecord::StatementInvalid`.
    The connection is now reconnected, and its transactions restored, before
    the transaction is committed.

    *Rafael Mendonça França*

*   Raise instead of returning from a `transaction` block whose nested
    `requires_new: true` block was interrupted after it returned, when the
    application rescued the interrupt. The outer block took the savepoint for
    its own transaction, sent no `COMMIT`, and returned with nothing committed.

    *Rafael Mendonça França*

*   Throw away a connection whose transaction was interrupted again while it
    was being cleaned up, instead of returning it to the pool inside that
    transaction, where the next request's writes are never committed.

    *Rafael Mendonça França*

*   Keep `readonly` and strict loading when `becomes` returns another class.

    `becomes` with a different class dropped the record's readonly flag and
    its strict loading setting, so a readonly record could be saved through
    the returned instance. Calling `becomes` with the same class already kept
    them.

    *Islam Gagiev*

*   Fix `where.associated` and `where.missing` to match records, not rows.

    Both matched the association by joining it, and a join returns one row per
    associated record. `where.associated` returned a record once per associated
    record it has, and `where.missing` matched a record as soon as one of its
    rows had no match, rather than none of them:

    ```ruby
    Post.where.associated(:comments).pluck(:id)
    # before: [1, 1, 1, 2]
    # after:  [1, 2]

    # An author whose posts have comments, but who also has a post without any.
    Author.where.missing(:comments).include?(author)
    # before: true
    # after:  false
    ```

    The association is matched with a subquery instead, so the associated table
    is no longer joined and conditions on it go in a block:

    ```ruby
    Post.where.associated(:comments) { where(approved: true) }
    ```

    That incompatibility is why the fix is opt-in, with
    `config.active_record.where_association_uses_subquery`. Enabled by
    `load_defaults 8.2`.

    *Ryuta Kamizono*

*   Fix writing and querying `bytea[]` columns on PostgreSQL.

    A binary value inside an array was sent as a bind parameter hash instead of
    text, so saving a record raised `PG::InvalidTextRepresentation`:

    ```ruby
    # t.binary :chunks, array: true
    Upload.create!(chunks: ["\x00\xFF".b])
    # => ActiveRecord::StatementInvalid before, saved now
    ```

    *Esteve Castells*

*   Remove deprecated `ActiveRecord::DatabaseConfigurations::HashConfig#pool`.

    *Rafael Mendonça França*

*   Remove deprecated `ActiveRecord::Base.signed_id_verifier_secret`.

    *Rafael Mendonça França*

*   Always raise `ActiveRecord::MissingRequiredOrderError` when an order dependent
    finder method (e.g. `#first`, `#last`) is called without `order` values on a
    model with no order columns to fall back on.

    Remove deprecated `config.active_record.raise_on_missing_required_finder_order_columns`.

    *Rafael Mendonça França*

*   Raise `ActiveRecord::ActiveRecordError` when calling `update_all` on a relation
    with `distinct`, `with` or `with_recursive`, like `delete_all` does.

    *Rafael Mendonça França*

*   Reset a collection association after `insert`, `insert_all`, `insert!`,
    `insert_all!`, `upsert` and `upsert_all`, dropping the unpersisted records
    it holds.

    Calling them with unpersisted records in the association was deprecated
    in Rails 8.1. Save those records first, or keep a reference to them before
    calling the bulk method.

    *Rafael Mendonça França*

*   Stop reconnecting a connection thrown away by a failed transaction
    rollback, which leaked it and its database session outside the pool.

    When the rollback of a nested transaction failed, the connection was
    removed from the pool and disconnected, but the outer transaction's
    rollback connected it again, and nothing ever closed it.

    *Rafael Mendonça França*

*   Keep a transaction block in its transaction when a reconnect for its first
    query fails while configuring the new connection, instead of running the
    block's next statements outside any transaction.

    *Rafael Mendonça França*

*   Roll back a transaction interrupted right after its `BEGIN`, instead of
    returning the connection to the pool inside that transaction.

    *Rafael Mendonça França*

*   Reconnect a PostgreSQL connection left busy by a query interrupted with
    `Timeout.timeout` or `Thread#raise`, instead of waiting for that query to
    finish.

    The interrupted query keeps running on the server until it finishes or
    reaches the server's `statement_timeout`, which can be set with the
    `variables` option in `database.yml`.

    *Cestercian*

*   Raise instead of returning from a transaction block whose connection was
    lost, when the `COMMIT` would otherwise reconnect and succeed on a
    connection with nothing to commit.

    *Rafael Mendonça França*

*   Fix `save` and `destroy` returning a truthy value when a `before_commit`
    callback rolls the transaction back with `ActiveRecord::Rollback`.

    The rollback was swallowed after the persistence call had captured its
    return status, so `save` returned `true` and `destroy!` did not raise
    although nothing was committed.

    *Andy Wang*

*   Honor MySQL `algorithm:` and `lock:` options in `add_foreign_key` and `remove_foreign_key`.

    The options were silently dropped, even when invalid, including in
    `change_table` and in `remove_reference` with `foreign_key: true`.

    *Sachin Ujjainkar*

*   Quote the role name in `PostgreSQLAdapter#session_auth=`.

    The argument was interpolated into `SET SESSION AUTHORIZATION` without
    quoting; it is now quoted as an identifier. Pass the role name as it is
    stored: a name that was already wrapped in quotes (`'"My Role"'`) must now
    be passed bare (`"My Role"`), and a mixed-case name is no longer folded to
    lower case. Passing `"DEFAULT"` (any case) still resets the session to the
    connection's default authorization.

    *Gannon McGibbon*

*   Fix a deadlock in `ConnectionPool#checkout` when the pinned connection or
    its lock is replaced concurrently.

    When using transactional tests, the pinned connection is unpinned at the end
    of an example and a new one is pinned at the start of the next. If another
    thread was in `checkout` during that window, it could lock the old connection
    and then verify the *new* pinned connection while holding the old one's lock,
    causing an ABBA deadlock with a thread checking out the new connection.

    `checkout` now captures the pinned connection and its lock, and only verifies
    the connection if both are still current after acquiring the locks, retrying
    otherwise.

    *VANDENBOGAERDE Nicolas*

*   Add `config.active_record.postgresql_adapter_unqualified_extension_names`
    to make `PostgreSQLAdapter#extensions` return extension names only.

    Since Rails 8.0 it can return a schema-qualified name, such as
    `"heroku_ext.pgcrypto"`. With this option it returns the extension name
    only, such as `"pgcrypto"`, as an extension has an unqualified name and
    does not belong to a schema.

    The option is enabled by `config.load_defaults 8.2`.

    *Yasuo Honda*

*   Fix `parallelize_teardown` blocks running against discarded connection pools.

    Since 8.1.4, Active Record discarded every connection pool before the
    application's `parallelize_teardown` blocks ran, so a block that used the
    database raised. The parent process also ran those blocks again, with no
    worker number. They now run only in the workers, with usable pools, and the
    parent discards its pools after the workers have exited.

    *Alan Lacerda*

*   Raise instead of dropping a transaction that already sent queries when `verify!` reconnects.

    On a lost connection, `verify!` and `reconnect!(restore_transactions: true)`
    reconnected and returned with no transaction open when the transaction
    already sent queries and so could not be restored. Later writes in the
    `transaction` block were committed at once, and its rollback did not undo
    them. In transactional tests, writes after a lost connection leaked into
    later tests. They now raise `ActiveRecord::ConnectionFailed` and leave the
    transaction open for the block to roll back.

    *Rafael Mendonça França*

*   Fix enum predicates on attributes declared with `encrypts`.

    `published?` compared the ciphertext with the enum value, so it always
    returned `false`. The encryption now wraps the enum, and any other
    attribute decoration, whichever is declared first.

    *Manh Kha*

*   Honor MySQL `algorithm:` and `lock:` options in `remove_reference`.

    `remove_reference(:posts, :user, algorithm: :inplace, lock: :none)` and
    `t.remove_references` in `change_table` silently dropped the options and
    ran a plain `ALTER TABLE`, even for an invalid algorithm.

    *Bastin*

*   Restore a savepoint when `reconnect!` loses the connection while sending its `SAVEPOINT`.

    The `SAVEPOINT` marked its own transaction as dirty, so the retry of
    `reconnect!` restored no transaction and returned with none open. Writes
    inside the `transaction` blocks were then committed at once, and a rollback
    of those blocks did not undo them.

    *Rafael Mendonça França*

*   Don't re-send a retryable query after its `retry_deadline` has passed.

    A query that failed with a connection error was re-sent once the reconnect
    finished, even when the reconnect itself took the query past its
    `retry_deadline`. It now raises the original error instead.

    *Rafael Mendonça França*

*   Save nested autosave changes of records added to an autosave `has_and_belongs_to_many`
    or `has_many :through` collection.

    An existing record without changes of its own lost the changes of its autosave
    associations when it was added to such a collection of a new record. They are now
    saved with the owner.

    Fixes #32476.

    *Édipo Féderle* and *Rafael Mendonça França*

*   Keep the enclosing `prevent_writes` when `connected_to`, `connected_to_all_shards`,
    or `connected_to_many` swaps only the shard.

    Writes inside `connected_to(shard:)`, `connected_to_all_shards`, or
    `connected_to_many(role: nil, shard:)` within `while_preventing_writes`
    or `connected_to(..., prevent_writes: true)` now raise
    `ActiveRecord::ReadOnlyError`.

    *Asım Mirza Çiftler* and *Kensuke Yanase*

*   Fix `encrypts` in a subclass adding the attribute to the `encrypted_attributes`
    of its parent and siblings.

    *Asım Mirza Çiftler*

*   Add `ActiveRecord::Relation#distinct_on` to keep the first record of each set
    of records with the same values in the given columns.

    ```ruby
    Message.order(:user_id, created_at: :desc).distinct_on(:user_id)
    # => the latest message of each user
    ```

    PostgreSQL uses `DISTINCT ON`. Other databases use the `ROW_NUMBER()` window
    function, which needs MySQL 8.0 or MariaDB 10.2.

    *Ali Ismayilov*

*   Prevent deadlocks between transactions that touch the same records through `touch: true` associations.

    Records are now sorted before their `before_commit` callbacks run: deepest
    `belongs_to ..., touch: true` chain first, then by table name, then by id.
    Concurrent transactions that touch the same parents now update them in the
    same order instead of the order the records were saved in.

    *Andrew Vit*

*   Fix a connection checkout waiting for its whole `checkout_timeout` after
    another thread failed to establish a connection.

    A connection that is being established counts towards the size of the pool,
    so a checkout that found the pool full because of one started to wait for
    a connection to be checked in. When that connection could not be
    established, nothing woke the waiting checkout, which raised
    `ActiveRecord::ConnectionTimeoutError` on a pool below its maximum size.
    It now establishes its own connection.

    *Rafael Mendonça França*

*   Fix a connection checkout waiting for its whole `checkout_timeout` while the pool has room.

    A checkout that found new connections blocked by a `disconnect` or
    `clear_reloadable_connections` in another thread could start to wait only
    after that operation had finished and made connections for the waiting
    threads, so nothing woke it. `flush` could also take the connection a
    checkin had just handed to a waiting thread, and unlike `remove` it did not
    make a new one for it. Either way the checkout raised
    `ActiveRecord::ConnectionTimeoutError` on a pool below its maximum size.

    *Rafael Mendonça França*

*   Deprecate passing a schema-qualified extension name to `enable_extension`
    and `disable_extension` on PostgreSQL in favor of the `:schema` option.

    An extension is not a schema object; the schema only names where its
    member objects go.

    ```ruby
    # Before
    enable_extension "heroku_ext.pgcrypto"

    # After
    enable_extension "pgcrypto", schema: "heroku_ext"
    ```

    `db/schema.rb` is dumped with the new syntax.
    `disable_extension` accepts `:schema` so that such a migration can be
    reverted. Migrations and schema files for 8.1 or earlier keep accepting
    the schema-qualified name without a warning.

    *Yasuo Honda*

*   Fix `in_batches` and `find_each` on a relation with an offset.

    The offset was applied again to every batch query and kept on the yielded
    relations, so batches skipped records and `update_all` / `delete_all` on
    them missed records.

    ```ruby
    Post.order(:id).offset(1).limit(3).in_batches(of: 2).update_all(views: 1)
    # Before: updates 1 record
    # After:  updates 3 records
    ```

    *Ryuta Kamizono*

*   Honor MySQL `algorithm:` and `lock:` options in `remove_timestamps`.

    This also applies them when `change_table` removes timestamps and when
    a migration reverts `add_timestamps`.

    *Kengo Johira*

*   Honor MySQL `algorithm:` and `lock:` options when removing multiple columns.

    *Andy Wang*

*   Don't wrap an ordered recursive CTE term in parentheses on SQLite.

    `with_recursive` with an `ORDER BY` in the recursive term generated
    `UNION ALL (SELECT ... ORDER BY ...)`, which SQLite rejects as invalid
    syntax inside a compound SELECT. The term is no longer parenthesized.

    *M Ibtehaj Nasar*

*   Batch over several columns with a row value comparison on PostgreSQL and SQLite.

    `find_each`, `find_in_batches` and `in_batches` over a composite primary key
    or several `cursor:` columns asked for each batch after the first with
    `a > x OR (a = x AND b > y)`. The database could only use that as a filter
    over an index on `(a, b)`, so every batch read again all the rows before the
    cursor, and walking a table took time proportional to the square of its
    size. When the columns are all in the same order, batches now ask for
    `(a, b) > (x, y)` instead, which reads the index from the cursor.

    *Jose Galisteo*

*   Support `enforced:` option of `add_check_constraint` on MySQL 8.0.16+.

    ```ruby
    add_check_constraint :products, "price > 0", name: "price_check", enforced: false
    # => ALTER TABLE `products` ADD CONSTRAINT price_check CHECK (price > 0) NOT ENFORCED
    ```

    MariaDB does not support `NOT ENFORCED`, so the option raises `ArgumentError` there.

    *Juanito Fatas*

*   Deprecate `ActiveRecord::Relation#joined_includes_values`.

    It was an internal helper for `eager_loading?` that was public by accident.
    Use `eager_loading?` to check whether a relation will be eager loaded.

    *Ryuta Kamizono*

*   Use identity columns for integer primary keys on PostgreSQL.

    `create_table` now creates the primary key as a
    `GENERATED BY DEFAULT AS IDENTITY` column instead of a `bigserial` one.
    Identity columns are the SQL standard way to generate column values, and
    the PostgreSQL wiki recommends them over `serial` for new applications.

    ```ruby
    class CreateItems < ActiveRecord::Migration[8.2]
      def change
        create_table :items
      end
    end
    ```

    ```sql
    CREATE TABLE "items" ("id" bigint GENERATED BY DEFAULT AS IDENTITY NOT NULL PRIMARY KEY)
    ```

    Migrations written for Rails 8.1 or older keep creating `bigserial`
    primary keys. The same migration with `ActiveRecord::Migration[8.1]`
    runs:

    ```sql
    CREATE TABLE "items" ("id" bigserial NOT NULL PRIMARY KEY)
    ```

    `bigserial` primary keys are now dumped as `id: :bigserial`, so `schema.rb`
    of an existing application changes when it is dumped again.

    Other columns become identity columns with `identity: true`, and the
    schema dumper keeps them in `schema.rb`:

    ```ruby
    create_table :items do |t|
      t.bigint :number, identity: true
    end
    ```

    Identity columns that already exist in the database are now dumped with
    `identity: true` too. Previously an identity primary key was dumped as
    `id: :bigint, default: nil`, which `schema.rb` loaded as a column that does
    not generate its values.

    *Yasuo Honda*

*   Fix `rename_table` on PostgreSQL to rename the primary key index regardless of the primary key's default.

    Previously the index was renamed only when the primary key had a sequence or a `uuid_generate_*()` or `gen_random_uuid()` default. A table keyed by `uuidv7()` or by a column with no default kept its old index name.

    Fixes #60112.

    *Darron Schall*

*   Fix explicit `nil` values being ignored for nullable columns with default functions.

    Previously, explicitly setting a nullable column to `nil` would be ignored and the
    database default function would be used instead.

    ```ruby
    # Schema: nullable column with default function
    t.timestamp :perform_at, default: -> { "CURRENT_TIMESTAMP" }

    # Before
    Model.create!(perform_at: nil).perform_at # => CURRENT_TIMESTAMP
    # After
    Model.create!(perform_at: nil).perform_at # => nil
    ```

    This applies with and without partial inserts. Columns that are not
    assigned still get their database default.

    *Max Romaniv*, *Andy Wang*

*   Fix duplicate `after_commit` callback registration for `dependent: :destroy_async` in class inheritance.

    *Yuji Teshima*

*   Fix `first(n)` on scoped `disable_joins` associations that take their order from a through association. It now returns up to `n` records in that order.

    *Andy Wang*

*   Allow requesting a named row-lock strength with `lock`, `lock!`, and
    `with_lock` by passing a symbol, resolved by the database adapter:

    ```ruby
    Account.lock(:no_key_update).find(1)  # SELECT ... FOR NO KEY UPDATE
    account.with_lock(:share) { ... }     # FOR SHARE / LOCK IN SHARE MODE
    ```

    PostgreSQL and MySQL support `:update` and `:share`. PostgreSQL also
    supports `:no_key_update` and `:key_share`. Both adapters raise
    `ArgumentError` for an unsupported strength. Previously, passing a symbol
    silently disabled locking.

    SQLite continues to ignore all lock clauses, including unknown lock
    strengths.

    On PostgreSQL, `:no_key_update` provides the same mutual exclusion
    between writers as `FOR UPDATE` without blocking the `FOR KEY SHARE`
    locks taken by foreign-key checks — so inserts into tables referencing
    the locked row no longer queue behind it.

    *Mikael Henriksson*

*   Clear `fallback_order` when calling `reorder`.

    Previously, `reorder(nil)` removed only explicit ordering, so a relation
    with a `fallback_order` was still ordered by it. `reorder` now replaces
    both explicit and fallback ordering.

    ```ruby
    Post.fallback_order(:title).reorder(nil)
    # SELECT "posts".* FROM "posts"
    ```

    When you merge a relation that uses `reorder`, Rails also replaces both
    orders on the receiver. Rails keeps a `fallback_order` that you set after
    `reorder` on the relation that you merge in.

    *Kengo Johira*

*   Ignore a schema cache dump that can't be deserialized instead of raising.

    A dump can reference classes that no longer exist, for instance after
    upgrading Rails, or be truncated. Loading it used to raise every time the
    schema cache was accessed, and prevented the application from booting with
    `config.active_record.check_schema_cache_dump_version = false`. A warning
    is now emitted, the error is reported to `Rails.error` as handled, and the
    schema is loaded from the database instead, as is already the case for an
    expired dump.

    *Lasha Abulashvili*

*   Bump the minimum supported SQLite version to 3.37.0.

    SQLite 3.37.0 introduced `pragma_table_list`, which the SQLite3 adapter
    has used to list tables and views since Rails 8.0 (#52354). On SQLite 3.35
    and 3.36, table listing and uncached schema discovery fail with
    "no such table: pragma_table_list"; make the requirement explicit.

    *Thomas Klemm*

*   Don't compare owner conditions when joining an association without a scope.

    Comparing the where clauses could serialize their bind values early, so a
    join raised `ActiveModel::RangeError` for an out of range condition in the
    target's default scope instead of matching no records.

    *Thomas Klemm*

*   Add `change_check_constraint` to change a check constraint between `ENFORCED`
    and `NOT ENFORCED` on PostgreSQL 19+.

    ```ruby
    change_check_constraint :products, name: "price_check", enforced: false
    # => ALTER TABLE "products" ALTER CONSTRAINT "price_check" NOT ENFORCED

    change_check_constraint :products, name: "price_check", enforced: true
    # => ALTER TABLE "products" ALTER CONSTRAINT "price_check" ENFORCED
    ```

    Changing a constraint to `ENFORCED` checks all existing rows.

    *Yasuo Honda*

*   Add `enforced:` option to `add_check_constraint` for PostgreSQL 18+.

    When `enforced: false` is passed, the constraint is created as `NOT ENFORCED`,
    so PostgreSQL does not check it when rows are inserted or updated.

    ```ruby
    add_check_constraint :products, "price > 0", name: "price_check", enforced: false
    # => ALTER TABLE "products" ADD CONSTRAINT price_check CHECK (price > 0) NOT ENFORCED
    ```

    *Juanito Fatas*

*   Fix lazily loading a `disable_joins` association ignoring the rest of its
    scope, such as `select`, `limit`, `includes`, `readonly`, and
    `strict_loading`.

    Only the conditions and order of the scope were applied.

    *Ryuta Kamizono*

*   Fix preloading a `readonly` `has_many :through` with conditions returning
    records that are not readonly.

    *William T. Nelson*

*   Deprecate passing the table name to `Arel::Table.new` positionally.

    `Arel::Table.new` now takes the table name as the `name:` keyword. The
    positional form that Rails 8.1 and earlier accept, and that many gems and
    apps use, keeps working with a deprecation warning.

    ```ruby
    Arel::Table.new(:users)        # deprecated
    Arel::Table.new(name: :users)
    ```

    *Thomas Klemm*

*   Find the existing check constraint by its name alone in `add_check_constraint`
    with `if_not_exists: true` and in `remove_check_constraint`.

    The `validate:` option was compared with the validated state of the existing
    constraint. Once a constraint added with `validate: false` had been validated,
    `add_check_constraint ..., validate: false, if_not_exists: true` tried to add
    it again, and `remove_check_constraint ..., validate: false` raised or, with
    `if_exists: true`, did nothing.

    *Yasuo Honda*

*   Ignore `validate:` and `enforced:` when `remove_foreign_key` looks up the
    foreign key to remove.

    These options were compared with the current state of the foreign key. Once a
    foreign key added with `validate: false` had been validated,
    `remove_foreign_key ..., validate: false` raised `ArgumentError`.

    *Yasuo Honda*

*   Return all records from `in_order_of` with `filter: false` when no values are left.

    An empty `values` list, or one where every value is dropped because the column
    cannot represent it, returned no records even with `filter: false`, which is
    documented to include all results. The relation is now returned unordered, as
    `Enumerable#in_order_of` does.

    ```ruby
    Post.in_order_of(:status, [], filter: false).count
    # Before: 0
    # After: Post.count
    ```

    *Carlos Daniel Pohlod*

*   Log source location when scoped order is ignored in batching.

    *fatkodima*

*   Add `config.active_record.association_scope_keeps_owner_conditions` to
    always apply the conditions tying the records of an association to the
    owner, and deprecate removing them with the association scope.

    `unscope(where: ...)`, `unscope(:where)`, and `rewhere` in an association
    scope could remove the foreign key condition when loading the association,
    so it loaded records of other owners, and `update_all`, `delete_all`, and
    `dependent: :delete_all` affected them. Preloading, eager loading, and
    joins already kept it. They could also remove or replace the polymorphic
    type condition of an `as:` association in every path, so the association
    loaded records it doesn't write: `taggings.create!` still stores the
    owner's `polymorphic_name`.

    When enabled (the default for new applications), these conditions are
    always applied. Otherwise the old behavior is kept with a deprecation
    warning, and in Rails 8.3 they will always be applied.

    ```ruby
    class Car < ActiveRecord::Base
      has_many :all_bulbs, -> { unscope(:where) }, class_name: "Bulb"
    end

    car.all_bulbs
    # Before: SELECT "bulbs".* FROM "bulbs"
    # After:  SELECT "bulbs".* FROM "bulbs" WHERE "bulbs"."car_id" = ?
    ```

    To load records of other owners, use a scope or a method instead of the
    association. To store a different polymorphic type for the owner,
    override `polymorphic_name`. To query records of another type, use
    `foreign_key:` and `where` instead of `as:`.

    ```ruby
    class User < ActiveRecord::Base
      def messages
        Message.where(sender: self).or(Message.where(recipient: self))
      end
    end

    class TaggedPost < Post
      def self.polymorphic_name = name
      has_many :taggings, as: :taggable
    end
    ```

    *Ryuta Kamizono*

*   Fix `has_many :through` with `disable_joins: true` ignoring the polymorphic
    type condition of an `as:` association in the chain.

    ```ruby
    class Post < ActiveRecord::Base
      has_many :taggings, as: :taggable
      has_many :tags, through: :taggings, disable_joins: true
    end

    post.tags
    # Before: SELECT "taggings"."tag_id" FROM "taggings" WHERE "taggings"."taggable_id" = ?
    # After:  SELECT "taggings"."tag_id" FROM "taggings" WHERE "taggings"."taggable_id" = ? AND "taggings"."taggable_type" = ?
    ```

    *Ryuta Kamizono*

*   Fix a `has_many :through` applying the default scope and STI type condition
    of its through model to the wrong table when the same table appears more
    than once in the chain.

    ```ruby
    class Comment < ActiveRecord::Base
      default_scope { where(deleted_at: nil) }
      has_many :children, class_name: "Comment", foreign_key: :parent_id
      has_many :grandchildren, through: :children, source: :children
    end

    comment.grandchildren
    # Before: grandchildren of deleted children were included
    # After:  the default scope also applies to the children
    ```

    *Ryuta Kamizono*

*   Fix grouped calculations and `pluck` returning uncast values for a column
    unknown to the schema.

    Grouping by or plucking a column of a joined subquery or a CTE now casts
    it with the column type the database reports for the result.

    ```ruby
    Topic.with(read_topics: Topic.select("id AS topic_id", :last_read)).joins(:read_topics).where(id: 1).pluck("read_topics.last_read")
    # => ["2004-04-15"] before
    # => [Thu, 15 Apr 2004] now
    ```

    *Ryuta Kamizono*

*   Fix preloading a `has_many :through` with conditions ignoring them when its
    through association is a `has_many :through` with conditions that preloads
    (or includes, or eager loads) the source association.

    *Ryuta Kamizono*

*   Fix preloading a scoped nested `has_many :through` association after a
    sibling association loaded its records.

    When its source association was itself a through association (or a
    `has_and_belongs_to_many`), its order or `readonly` was dropped; when its
    through association was, its conditions were.

    ```ruby
    class Magazine < ActiveRecord::Base
      has_many :sections
      has_many :articles, through: :sections
      has_many :latest_articles, -> { order(id: :desc) }, through: :sections, source: :articles
    end

    class Section < ActiveRecord::Base
      has_and_belongs_to_many :articles
    end

    Magazine.preload(:articles, :latest_articles).first.latest_articles # => now sorted by id desc
    ```

    *Clément Joubert*

*   Fix joining through an association whose scope has references and includes
    aliasing a later join of an included table.

    ```ruby
    class Customer < ActiveRecord::Base
      has_many :orders, -> { order("orders.id DESC") }
    end

    class Order < ActiveRecord::Base
      has_many :items
      default_scope { includes(:items) }
    end

    Customer.joins(orders: :items).merge(Item.where(name: "ball"))
    # Before: joined `items` as `items_orders` => no such column: items.name
    ```

    *Wei-Lun Li*

*   Fix `ArgumentError` when preloading an ordered `has_many :through` whose
    source is a loaded `has_and_belongs_to_many` or `:through` association
    holding a record no query returned, such as a new record.

    Such records have no place in the order; they now come last, in the order
    they were loaded.

    *Clément Joubert*

*   Fix `where` and `having` not parenthesizing bound SQL literals passed as Arel nodes.

    An `OR` in such a node could escape a neighbouring condition, including
    association and STI constraints, and return extra rows.

    ```ruby
    Post.where(Arel.sql("id = ? OR id = ?", 1, 2)).where(author_id: 3)
    # Before: WHERE id = 1 OR id = 2 AND "posts"."author_id" = 3
    # After:  WHERE (id = 1 OR id = 2) AND "posts"."author_id" = 3
    ```

    *Thomas Klemm*

*   Deprecate `unscope(where: :column)` removing conditions on other tables.

    An unqualified column passed to `unscope(where: ...)` currently removes
    conditions on every table that has a column of that name, including
    joined and eager loaded tables. In Rails 8.3 it will only remove
    conditions on the relation's own table.

    ```ruby
    Post.joins(:comments).where(body: "post", comments: { body: "test" }).unscope(where: :body)
    # DEPRECATION WARNING: ... also removes conditions on other tables (comments.body) ...
    ```

    Qualify the column with the table name to unscope conditions on another table:

    ```ruby
    Post.joins(:comments).where(comments: { body: "test" }).unscope(where: { comments: :body })
    Post.joins(:comments).where(comments: { body: "test" }).unscope(where: "comments.body")
    ```

    *Ryuta Kamizono*

*   Cast and freeze a model's attribute defaults when its schema is loaded.

    Unless the model declares an attribute with a `default:`, each default is
    now type cast and frozen once, when the schema loads, instead of being
    cast the first time a new record reads it. Two things can change for
    custom types and coders.

    A type's `cast`, through `deserialize`, now receives the default of a
    column that has none, which is `nil`, including for `NOT NULL` columns.
    A type that overrides `cast` rather than `cast_value` must handle `nil`
    the way `ActiveModel::Type::Value#cast` does, or the schema fails to load.

    A record works on a `dup` of the frozen default value. A mutable default,
    such as the object a `serialize` coder returns for `nil`, must copy its
    own state in `initialize_copy`, or changing it on a record raises
    `FrozenError`.

    *Aaron Patterson*

*   Qualify unscope values with table name when merging relations.

    Fixes an issue where merging a relation with an `unscope(where: ...)`
    clause unscoped conditions on joined or eager loaded tables that share
    the same column name.

    *Helmi Pradita*

*   Fix preloading a `has_many :through` association whose scope has conditions
    and `preload` or `eager_load` not loading the nested associations.

    Only `includes` in the scope was applied, so the nested association was
    loaded with a query per record, or raised under `strict_loading`.

    ```ruby
    class Tagging < ActiveRecord::Base
      belongs_to :post
    end

    class Tag < ActiveRecord::Base
      has_many :taggings
      has_many :active_posts, -> { preload(:comments).where(taggings: { active: true }) },
        through: :taggings, source: :post
    end

    posts = Tag.preload(:active_posts).first.active_posts
    posts.map { |post| post.comments.to_a }
    # => no longer runs a query per post
    ```

    *Kengo Johira*

*   Fix a `fallback_order` being ignored by a `disable_joins` through association.

    An explicit order in an association's scope was carried over to the
    queries the chain is split into, but a `fallback_order` was dropped, so the
    records came back in whatever order the database returned them.

    ```ruby
    class Author < ApplicationRecord
      has_many :comments, through: :posts
      has_many :ratings, -> { fallback_order(value: :desc) },
        through: :comments, disable_joins: true
    end
    ```

    *Carlos Pohlod*

*   Fix `eager_load` of associations to models without a primary key.

    Every parent got only the first loaded record: a `has_many` kept one
    record per parent, and parents after the first got the first parent's
    record.

    *Kengo Johira*

*   Cast numeric values to the scale of the PostgreSQL `money` type.

    `money` only rounded strings to its scale, so a numeric value was held
    unrounded and as given, while it was rounded on save and read back as a
    `BigDecimal`.

    ```ruby
    # t.money :wealth

    record = Post.new(wealth: 10.004)
    record.wealth # => 10.004 before, now 0.1e2
    ```

    *Ryuta Kamizono*

*   Fix nested preloads under a `:through` association attaching their
    records to copies instead of the records the owners hold.

    ```ruby
    Author.strict_loading.preload(:comments, comments: :ratings).first.comments.first.ratings
    # => raised ActiveRecord::StrictLoadingViolationError
    ```

    When the owners already had the through association loaded, the nested
    association was preloaded on fresh copies of its records, so it raised
    with `strict_loading`, and without it was loaded again lazily, one query
    per record. Nested preloads now always use the records held by the owners.

    Fixes #49197.

    *Clément Joubert*

*   Retry `ActiveRecord::SerializationFailure` on queries that opted into retries.

    A serialization failure rolls back whatever the statement was part of, so a
    statement that was not part of an open transaction can be re-run on the same
    connection, exactly as `ActiveRecord::Deadlocked` already is.

    *Adrianna Chang*

*   Fix `in_order_of` modifying the receiver relation.

    `in_order_of` added the referenced table to the receiver's
    `references_values` instead of only the returned relation's, so it
    raised `ActiveRecord::UnmodifiableRelation` on a loaded relation.

    ```ruby
    posts = Post.all.load
    posts.in_order_of("posts.id", [3, 4, 1])
    # => ActiveRecord::UnmodifiableRelation before, now the ordered relation
    ```

    *Ryuta Kamizono*

*   Fix `merge` dropping `RECURSIVE` from a relation built with `with_recursive`.

    The recursive flag is now kept with the relation's other values, so
    `merge`, `only`, and `or` keep it, and `except(:with)` and `unscope(:with)`
    remove it along with the CTEs.

    ```ruby
    Post.all.merge(Post.with_recursive(post_and_replies: [...])).to_sql
    # => "WITH post_and_replies AS (...)" before, now "WITH RECURSIVE post_and_replies AS (...)"
    ```

    *Ryuta Kamizono*

*   Fix `one?` and `many?` on grouped relations.

    A grouped count returns a hash, so `one?` returned `false` for a single
    group and `many?` raised a `TypeError`. They now count the groups, which
    matches the number of records the relation loads.

    ```ruby
    Post.joins(:comments).group(:id).many?
    # => TypeError before, now true when more than one post has comments
    ```

    *Wei-Lun Li*

*   Fix `in_batches(use_ranges: true)` yielding relations that keep an ignored `fallback_order`.

    Batching ignores `fallback_order` like an explicit order, but the ranged
    relations still carried it, adding a needless `ORDER BY` to each batch.

    *Clément Joubert*

*   Support `unscope(:fallback_order)`.

    `unscope(:fallback_order)` removes the fallback order and keeps the explicit order.
    `unscope(:order)` removes the explicit order and keeps the fallback order.

    ```ruby
    Post.order(:id).fallback_order(:title).unscope(:fallback_order)
    # SELECT "posts".* FROM "posts" ORDER BY "posts"."id" ASC
    ```

    *Kengo Johira*

*   Fix eager loading with `limit` or `offset` on a relation with a `fallback_order`.

    The `SELECT DISTINCT` of primary keys ignored `fallback_order`, which raised
    on PostgreSQL and MySQL because the `ORDER BY` columns were missing from
    its select list.

    ```ruby
    Post.eager_load(:comments).fallback_order(:title).limit(2).offset(1)
    # => PG::InvalidColumnReference before, now loads the records
    ```

    *Clément Joubert*

*   Fix subclasses missing `enum` definitions added to their parent class later.

    `defined_enums` on a subclass that already existed did not include an enum
    added to its parent afterwards.

    *Ryuta Kamizono*

*   Fix assigning an `attr_readonly` attribute added to a parent class not raising
    on a subclass whose attribute methods were already generated.

    *Ryuta Kamizono*

*   Fix subclasses missing `attr_readonly` attributes added to their parent class later.

    A subclass that had already declared readonly attributes of its own did
    not see attributes declared readonly on its parent afterwards, so they
    could be changed and saved on the subclass.

    *Kengo Johira*

*   Fix subclasses missing `composed_of` aggregations added to their parent class later.

    A subclass that had already defined an aggregation of its own did not see
    aggregations added to its parent afterwards, so `reflect_on_aggregation`
    returned `nil` and `where` could not expand the value object.

    *Kengo Johira*

*   Fix preloading a `has_one :through` or `has_many :through` association when
    its through and source models share a table, such as STI subclasses.

    Source conditions, including the STI type condition, were merged into the
    through model's query, where they filtered the through records instead of
    the source records. They are now applied by the source preloader.

    Fixes #43657.

    *Masaki Ozawa*

*   Fix counter caches being incremented twice when creating a new record with
    a `has_many :through` association and `partial_inserts` disabled.

    The counter incremented in memory on the unsaved owner was written by the
    `INSERT`, and then incremented again by the join model's `belongs_to`
    counter cache. Unchanged counter cache columns are now omitted from the
    `INSERT`, as they already are when `partial_inserts` is enabled.

    Fixes #47555.

    *Masaki Ozawa*

*   Fix preloading a scoped `has_many :through` association reusing the
    source records already loaded by an unscoped one, ignoring its scope.

    ```ruby
    class Author < ActiveRecord::Base
      has_many :categorizations
      has_many :categorized_posts, through: :categorizations, source: :post
      has_many :categorized_posts_desc, -> { order(id: :desc) }, through: :categorizations, source: :post
    end

    Author.preload(:categorized_posts, :categorized_posts_desc).first.categorized_posts_desc # => now sorted by id desc
    ```

    Fixes #56110.

    *Clément Joubert*

*   Add a `checkout_wait.active_record` notification.

    It is emitted when a connection checkout waits because the pool is full,
    and its duration is the time spent waiting, so pool saturation can be
    measured without patching `ConnectionPool`.

    *Andrew Fader*

*   Pass the association's human name unchanged to `restrict_with_error` messages.

    The `restrict_dependent_destroy` messages interpolate `%{record}`, which is
    always downcased. That reads well in English, but locales that capitalize
    nouns, like German, end up with "abhängige firmen". The untouched name is now
    also available as `%{association_name}`:

    ```yaml
    de:
      activerecord:
        errors:
          messages:
            restrict_dependent_destroy:
              has_many: "Datensatz kann nicht gelöscht werden, da abhängige %{association_name} existieren"
    ```

    Fixes #21064.

    *Jason Lee*

*   Fix subclasses missing associations added to their parent class later.

    A subclass that defined an association of its own kept a copy of the
    parent's reflections, so an association added to the parent afterwards
    (for example by an engine or a concern loaded later) had its methods on the
    subclass, but raised `ActiveRecord::AssociationNotFoundError` when called.

    ```ruby
    class Post < ActiveRecord::Base; end
    class FancyPost < Post
      has_many :tags
    end
    Post.has_many :comments

    FancyPost.first.comments # => no longer raises
    ```

    Fixes #20678.

    *Jason Lee*

*   Wrap the PostgreSQL driver's null byte error in `ActiveRecord::NullByteError`.

    PostgreSQL cannot store null bytes (`\0`) in text columns. Previously the
    `pg` gem raised a generic `ArgumentError`, which could only be rescued by
    catching every `ArgumentError` or matching on the message. It is now wrapped
    in `ActiveRecord::NullByteError`, with the original error available as `#cause`.

    Applications can rescue it to strip the null bytes, validate the input, or
    reject the request, without any change to stored data.

    This changes which rescue clauses catch the error. `NullByteError` is a
    subclass of `ActiveRecord::StatementInvalid`, not `ArgumentError`, so code
    that rescued `ArgumentError` around queries to handle null bytes no longer
    catches it and should rescue `ActiveRecord::NullByteError` instead. Code
    that rescues `ActiveRecord::StatementInvalid` or `ActiveRecord::ActiveRecordError`
    now catches it too.

    ```ruby
    begin
      Book.create!(name: "a\0b")
    rescue ActiveRecord::NullByteError
      # handle invalid input
    end
    ```

    To render it as a 400 Bad Request, add it to `rescue_responses`:

    ```ruby
    config.action_dispatch.rescue_responses["ActiveRecord::NullByteError"] = :bad_request
    ```

    *Simon Isler*

*   Fix preloading a `has_many :through` association with `source_type` and
    conditions on the through table.

    Loading such an association normally or with `eager_load` worked, but
    preloading it raised, since the source query didn't join the through table.

    ```ruby
    class Tag < ActiveRecord::Base
      has_many :taggings
      has_many :second_tagged_posts, -> { where(taggings: { comment: "second" }) },
        through: :taggings, source: :taggable, source_type: "Post"
    end

    Tag.preload(:second_tagged_posts).to_a
    # => no longer raises `ActiveRecord::StatementInvalid`
    ```

    *Ryuta Kamizono*

*   Fix preloading a `has_many :through` association with `source_type` or
    `disable_joins` and conditions reusing already loaded source records
    without the conditions.

    ```ruby
    class Tag < ActiveRecord::Base
      has_many :taggings
      has_many :tagged_posts_by_bob, -> { joins(:author).where(authors: { name: "Bob" }) },
        through: :taggings, source: :taggable, source_type: "Post"
    end

    Tag.preload(taggings: :taggable).preload(:tagged_posts_by_bob).first.tagged_posts_by_bob
    # => no longer includes posts by other authors
    ```

    *Ryuta Kamizono*

*   Fix preloading a scoped `has_many :through` association reusing the
    through records already loaded by an unscoped one.

    ```ruby
    class Post < ActiveRecord::Base
      has_many :taggings
      has_many :tags, through: :taggings
      has_many :inactive_tags, -> { where(active: false) }, through: :taggings, source: :tag
    end

    Post.preload(:tags, :inactive_tags).first.inactive_tags # => no longer includes active tags
    ```

    Fixes #57861.

    *Ryuta Kamizono*

*   Fix preloading a `has_many :through` / `has_one :through` association with
    `source_type` when the through association is already loaded.

    The source records were preloaded for all already loaded through records,
    including ones whose polymorphic type doesn't match `source_type`, which
    could raise `NameError` for an unknown type. And a Symbol `source_type`
    never matched the stored type, so the association was preloaded as empty.

    ```ruby
    Tag.preload(:taggings, :tagged_posts)        # no longer preloads non-Post taggables
    Club.preload(:sponsor, :sponsored_member)    # source_type: :Member works
    ```

    *Ryuta Kamizono*

*   Exclude `fallback_order` from aggregate calculations.

    Calculations such as `count` and `sum` now remove fallback ordering where they
    already remove explicit ordering. This avoids invalid SQL on PostgreSQL,
    including `distinct.count` with a custom select.

    *Kengo Johira*

*   Exclude `fallback_order` in `Relation#exists?`.

    Previously, `exists?` only excluded explicit `order` values, causing
    `fallback_order` to be retained in the query.

    *Kengo Johira*

*   Decode and encode PostgreSQL `integer[]` and `bigint[]` columns in C.

    `OID::Array` now gives pg `PG::TextDecoder::Integer` and
    `PG::TextEncoder::Integer` as element coders, so reading or writing an
    integer array no longer allocates one String per element.

    An empty or whitespace-only element now deserializes to `0` instead of
    `nil`. PostgreSQL never returns one for an integer array column, so this
    only affects an integer array attribute declared over a text array column
    holding such elements.

    *Clément Joubert*

*   Deprecate the option accessors on `ColumnDefinition`.

    Use `options` instead, for example `column.options[:limit]` instead of
    `column.limit`.

    *Sampo Kuokkanen*

*   Keep query block scoped optimizer hints on the subquery for `count` with
    `limit`/`offset`/`distinct` on MySQL.

    Previously all optimizer hints were moved to the outer query, where table
    level hints like `INDEX(posts idx)` could not resolve their tables and were
    silently ignored. Now only statement level hints (`MAX_EXECUTION_TIME`,
    `RESOURCE_GROUP`, and `SET_VAR`) are placed on the outer query, even when
    multiple hints are given in one string.

    The global scope hints are listed in
    https://dev.mysql.com/doc/refman/en/optimizer-hints.html.

    ```ruby
    Post.optimizer_hints("MAX_EXECUTION_TIME(50000)", "NO_RANGE_OPTIMIZATION(posts idx)").limit(5).count
    # SELECT /*+ MAX_EXECUTION_TIME(50000) */ COUNT(count_column) FROM
    #   (SELECT /*+ NO_RANGE_OPTIMIZATION(posts idx) */ ... LIMIT 5) subquery_for_count
    ```

    *Ryuta Kamizono*

*   Fix `left_joins` and `eager_load` dropping an intermediate join when the
    same through association is joined from different parent paths.

    The second path reused the intermediate join of the first path, so it
    silently returned values from the wrong records instead of raising an error:

    ```ruby
    # `current_location` and `storing_location` are both `Location`s, which
    # `has_one :setting, through: :setting_association`.
    Book.left_joins(current_location: :setting, library: { storing_location: :setting })
    ```

    *Masaki Ozawa*

*   Deprecate `ActiveRecord::Validations::NumericalityValidator`.

    Active Record now uses `ActiveModel::Validations::NumericalityValidator`
    directly. The old constant still works, with a deprecation warning, so code
    that checks the validators of a model keeps working:

    ```ruby
    case validator
    when ActiveRecord::Validations::NumericalityValidator # Deprecated.
    when ActiveModel::Validations::NumericalityValidator  # Use this instead.
    end
    ```

    *Bruno Costanzo*

*   Scope `immutable_strings_by_default` to string columns.

    The setting applied to every column whose type happened to subclass
    `ActiveModel::Type::String`, which was never the intent. `text` columns and
    PostgreSQL's `xml`, `citext`, `ltree`, `tsvector` and `macaddr` columns were
    therefore inferred as `:string`, losing their type, and in some cases their
    own serialization and comparison behavior with it.

    Only `:string` columns are inferred as `:immutable_string` now. Note that
    `text` columns are no longer affected by the setting.

    *Ryuta Kamizono*

*   Fix `where` with an array of objects that delegate `#id`.

    Such objects were expanded to their ids only when passed alone or in a one
    element array, so a longer array was compared against `NULL`:

    ```ruby
    Author.where(id: [decorator.new(author_one), decorator.new(author_two)])
    # WHERE "authors"."id" IN (NULL)
    ```

    *Ryuta Kamizono*

*   Allow Active Record objects in the tuple `where` syntax.

    The single column syntax already accepts records, so the tuple syntax now
    accepts them too, and a record is expanded to its primary key values.

    ```ruby
    Cpk::Book.where([:author_id, :id] => book)
    Cpk::Book.where([:author_id, :id] => [book_one, book_two])
    ```

    *Ryuta Kamizono*

*   Fix `in_order_of` returning no records for types whose serialized value
    changes when serialized again, like deterministic encryption, `json`
    columns and `serialize` coders.

    *Bruno Costanzo*

*   Use native `ALTER TABLE ... RENAME COLUMN` for `rename_column` on SQLite.

    `rename_column` rebuilt the table and copied index, check constraint and
    virtual column SQL as written, so it failed when that SQL used the renamed
    column. The rebuild also dropped triggers on the table, broke foreign keys
    from other tables to the column, and lost a string primary key. SQLite
    updates all of these when it renames the column itself.

    *Bruno Costanzo*

*   Deprecate `config.active_record.raise_on_assign_to_attr_readonly`.

    It has been a framework default since version 7.1, and keeping it as
    a configuration flag is preventing further optimization of attribute
    accessors. It will be removed in Rails 8.3.

    *Jean Boussier*

*   Bump the minimum supported MySQL version to 5.7.9.

    This drops the workarounds for indexing `utf8mb4` `varchar(255)` columns.
    On MySQL 5.6, InnoDB created tables as `ROW_FORMAT=COMPACT`, whose 767 byte
    index prefix is too small for `varchar(255)` at four bytes per character,
    so such an index required `innodb_file_per_table`,
    `innodb_file_format = 'Barracuda'` and `innodb_large_prefix` to be enabled
    on the server. Active Record worked around that by emitting
    `ROW_FORMAT=DYNAMIC` on every `CREATE TABLE`, and by refusing to create a
    `utf8mb4` database when the server was not configured that way. 5.7.9 is
    the version where `innodb_default_row_format` defaults to `DYNAMIC`
    (MariaDB 10.2.2), so neither is needed any more and tables are created
    without an explicit `ROW_FORMAT`.

    *Ryuta Kamizono*

*   Truncate tables shadowed by a same-named table earlier on the PostgreSQL
    `search_path`.

    `db:truncate_all` and the reset of parallel test databases truncated the
    table a bare name resolves to twice and left the shadowed one untouched.
    They also failed on a table whose name contains a dot.

    *Sergei Malykh*

*   Fix `remove_index` and `index_exists?` in migrations declaring version 4.2
    to honor `table_name_prefix` and `table_name_suffix`.

    With a prefix set, `remove_index` raised `ArgumentError: Index name '...'
    on table '...' does not exist`, and `index_exists?` returned `false` for an
    index that exists.

    *Carlos Daniel Pohlod*

*   Raise the original error when SQLite rolls back a transaction on its own.

    When a statement or `COMMIT` fails with errors such as `SQLITE_FULL`, the
    original error is raised instead of "cannot rollback - no transaction is
    active", records saved in the transaction are no longer `persisted?`, and
    `after_rollback` callbacks run.

    *Cole Robertson*

*   Dump `create_schema` with `if_not_exists: true` for every schema that holds
    a dumped extension.

    A relocatable extension, such as `btree_gin` or `pg_trgm`, can live in a schema
    that `dump_schemas` does not cover. The Ruby schema dump wrote
    `enable_extension "extensions.btree_gin"` without `create_schema` for it, and
    `db:schema:load` failed with `PG::InvalidSchemaName`. When the schema was in
    `dump_schemas`, the dump wrote `create_schema "extensions"`, and the load
    failed with `PG::DuplicateSchema` where the schema exists already, as on Supabase.
    The dump now writes `create_schema "extensions", if_not_exists: true` in both cases.

    *Tusshar Laddha*

*   Fix `eager_load` with a `limit` on a relation that joins a CTE.

    Working out whether the limit could be applied to the joined query took the
    name of the CTE for an association name:

    ```ruby
    Post.with(commented_posts: Comment.select(:post_id))
      .joins(:commented_posts).eager_load(:author).limit(2)
    # ActiveRecord::ConfigurationError: Can't join 'Post' to association named
    # 'commented_posts'; perhaps you misspelled it?
    ```

    *Ryuta Kamizono*

*   Fix the order of joins when `eager_load` or `left_joins` is combined with
    joins merged from a relation of another model.

    The join built by `eager_load`, and the one built from the association names
    passed to `left_joins`, are rooted at the base table, so they have to come
    before the joins merged in from a relation of another model, since those
    depend on the tables they bring in. They were emitted after them instead,
    which produced an invalid query:

    ```ruby
    Post.eager_load(:comments).merge(Comment.left_joins(:user))
    # before: ... FROM "posts"
    #             LEFT OUTER JOIN "users" ON "users"."id" = "comments"."user_id"
    #             LEFT OUTER JOIN "comments" ON "comments"."post_id" = "posts"."id"
    # after:  ... FROM "posts"
    #             LEFT OUTER JOIN "comments" ON "comments"."post_id" = "posts"."id"
    #             LEFT OUTER JOIN "users" ON "users"."id" = "comments"."user_id"

    Post.left_joins(:comments).merge(Comment.joins(:ratings))
    # before: ... FROM "posts"
    #             INNER JOIN "ratings" ON "ratings"."comment_id" = "comments"."id"
    #             LEFT OUTER JOIN "comments" ON "comments"."post_id" = "posts"."id"
    # after:  ... FROM "posts"
    #             LEFT OUTER JOIN "comments" ON "comments"."post_id" = "posts"."id"
    #             INNER JOIN "ratings" ON "ratings"."comment_id" = "comments"."id"
    ```

    *Ryuta Kamizono*

*   Move adapter-specific migration version compatibility into the connection adapters.

    The adjustments that `ActiveRecord::Migration::Compatibility` applied through
    `adapter_name` checks, such as the `timestamp` type for `:datetime` in
    `Migration[6.1]` on PostgreSQL, are now defined by each adapter. Migrations on
    the bundled adapters produce the same schema and the same verbose output as
    before, with one exception: on PostgreSQL, a migration declaring 7.0 or
    earlier that passes `force:` to `disable_extension` now keeps that value
    instead of having it replaced by `:cascade`. Adapters that patched those
    classes to adjust the behavior for their database should define it through
    `compatibility_behavior_for` instead.

    Adapters that subclass a bundled adapter now inherit its adjustments, which
    the previous `adapter_name` checks never applied to them. On a PostgreSQL
    subclass, for example, `disable_extension` in a migration declaring 7.0 or
    earlier now adds `CASCADE`, and `:datetime` in one declaring 6.1 or earlier
    becomes `timestamp` when `datetime_type` is `:timestamptz`. An adapter that
    does not want an inherited adjustment can override
    `compatibility_behavior_for` to return a subclass of the bundled behavior
    that overrides that operation.

    *Yasuo Honda*

*   Fix `has_many`/`has_one :through` associations with `disable_joins: true`
    raising when the owner's foreign key is composite.

    *Federico Carrocera*

*   Fix `where` with a `Range` of value objects on a single-mapping `composed_of`
    attribute.

    Range endpoints now go through the mapping, like single values and arrays do.
    Before, they were used as-is, so both ends became `NULL`:

    ```ruby
    Customer.where(balance: Money.new(150)..Money.new(250))
    # before: ... WHERE "customers"."balance" BETWEEN NULL AND NULL
    # after:  ... WHERE "customers"."balance" BETWEEN 150 AND 250
    ```

    *Kushagra Singh*

*   Combine constraint operations into the single `ALTER TABLE` statement emitted by
    `change_table` with `bulk: true`.

    `add_foreign_key`, `remove_foreign_key`, `add_check_constraint` and
    `remove_check_constraint` are now combinable on every adapter that supports
    bulk alter (MySQL and PostgreSQL), as are `add_unique_constraint`,
    `remove_unique_constraint`, `add_exclusion_constraint` and
    `remove_exclusion_constraint` on PostgreSQL.

    ```ruby
    change_table :posts, bulk: true do |t|
      t.bigint :reviewer_id
      t.foreign_key :authors, column: :reviewer_id
      t.check_constraint "views >= 0", name: "views_check"
      t.remove_foreign_key :authors, column: :editor_id
    end
    ```

    Before, each constraint flushed the pending `ALTER TABLE` and ran on its own.
    Now all four operations are applied in one statement.

    *Ryuta Kamizono*

*   Stop `connected_to` from changing the role and shard of a thread that shares
    the execution state.

    `ActionController::Live` copies the request's execution state into the
    streaming thread, but both threads kept using the same `connected_to` stack.
    When the request thread left a `connected_to` block, for example the one
    opened by the shard selector middleware, the streaming thread lost its shard
    and role too. The stack is now replaced instead of modified in place.

    Fixes #58870.

    *Suliman Abdulrazzaq*

*   Fix `change_column` in migrations declaring version 5.1 or earlier to honor
    `table_name_prefix` and `table_name_suffix` for `:default`, `:null`, and
    `:comment` on PostgreSQL.

    With `config.active_record.table_name_prefix = "p_"`:

    ```ruby
    class AddDefaultToPostsTitle < ActiveRecord::Migration[5.1]
      def change
        change_column :posts, :title, :string, default: "untitled"
      end
    end
    ```

    Before:

    ```sql
    ALTER TABLE "p_posts" ALTER COLUMN "title" TYPE character varying
    ALTER TABLE "posts" ALTER COLUMN "title" SET DEFAULT 'untitled'
    ```

    After:

    ```sql
    ALTER TABLE "p_posts" ALTER COLUMN "title" TYPE character varying
    ALTER TABLE "p_posts" ALTER COLUMN "title" SET DEFAULT 'untitled'
    ```

    *Yasuo Honda*

*   Honor an explicit `type:` on `add_reference` and `add_belongs_to` on SQLite
    in migrations declaring version 6.0 or earlier.

    ```ruby
    class AddUserToPosts < ActiveRecord::Migration[6.0]
      def change
        add_reference :posts, :user, type: :bigint
      end
    end
    ```

    Before:

    ```sql
    ALTER TABLE "posts" ADD "user_id" integer
    ```

    After:

    ```sql
    ALTER TABLE "posts" ADD "user_id" bigint
    ```

    *Yasuo Honda*

*   Add `maintenance_database` option to the PostgreSQL adapter.

    `bin/rails db:create`, `db:drop` and `db:purge` connect to the `postgres`
    database by default. Some managed PostgreSQL services, such as
    DigitalOcean, do not provide a `postgres` database, so these tasks fail
    there. `maintenance_database` sets the database to connect to instead,
    like the `--maintenance-db` option of `createdb`.

    ```yaml
    production:
      adapter: postgresql
      database: blog_production
      maintenance_database: defaultdb
    ```

    *Yasuo Honda*

*   Treat `false` as disabled for `idle_timeout`, `reaping_frequency` and `max_age`
    in `database.yml`.

    These options raised `NoMethodError` on boot when set to `false`, which YAML
    also produces for `off` and `no`. `false` now disables them, like the
    documented `0`. `idle_timeout` additionally accepts `true` for its default,
    since unlike the other two it has one.

    *Carlos Daniel Pohlod*

*   Do not dump PostgreSQL tables, enum types and schemas that belong to an
    extension.

    Tables, enum types and schemas created by `CREATE EXTENSION`, such as
    `spatial_ref_sys` of PostGIS, `part_config` of pg_partman or the `citus`
    schema of Citus, are recorded in `pg_depend` as members of the extension
    (`deptype = 'e'`): `CREATE EXTENSION` creates them, `DROP EXTENSION` drops
    them, and PostgreSQL refuses to drop or recreate them on their own.
    Listing them in `db/schema.rb` therefore made the file impossible to load,
    while `enable_extension` alone already brings them back, as
    `CREATE EXTENSION` does in `structure.sql`. Objects an application attaches
    to an extension itself with `ALTER EXTENSION ... ADD` are left out too, as
    `pg_dump` leaves them out.

    Before:

    ```ruby
    enable_extension "postgis"

    create_table "posts", force: :cascade do |t|
      ...
    end

    create_table "spatial_ref_sys", primary_key: "srid", id: :integer, default: nil, force: :cascade do |t|
      ...
    end
    ```

    After:

    ```ruby
    enable_extension "postgis"

    create_table "posts", force: :cascade do |t|
      ...
    end
    ```

    *Yasuo Honda*

*   Do not schema-qualify PostgreSQL extensions whose control file fixes their
    schema, nor tables and enum types in the current schema, when dumping
    `db/schema.rb`.

    Before:

    ```ruby
    enable_extension "pg_catalog.plpgsql"

    create_table "public.posts", force: :cascade do |t|
    ```

    After:

    ```ruby
    enable_extension "plpgsql"

    create_table "posts", force: :cascade do |t|
    ```

    *Yasuo Honda*

*   Make `db:schema:load` work with MySQL client 9.4 and later.

    From 9.4.0 on, the client by default passes the `SOURCE` command to the
    server as SQL instead of handling it itself, and the server rejects it with a
    syntax error. The SQL structure file is now read from standard input instead.

    *Yasuo Honda*

*   Drop the explicit `SET FOREIGN_KEY_CHECKS` statements from MySQL `db:schema:load`.

    Dumps written by `mysqldump` since MySQL 4.1.1 and by `mariadb-dump` since
    its first release set `FOREIGN_KEY_CHECKS = 0` themselves, so foreign key
    checks stay disabled during the load without them.

    If you pass `--compact` in `structure_dump_flags`, the dump leaves it out, so
    add it back on load:

        ActiveRecord::Tasks::DatabaseTasks.structure_load_flags = ["--init-command=SET FOREIGN_KEY_CHECKS = 0"]

    *Yasuo Honda*

*   Avoid deadlocks when concurrent `find_or_create_by` calls read back the same
    record within MySQL transactions.

    Use a shared lock for the read after a duplicate insert, preserving visibility
    under REPEATABLE READ without upgrading competing shared locks to exclusive locks.
    This also applies to `create_or_find_by` and the bang variants of both methods.

    Fixes #54281.

    *Kirsten Westeinde*

*   Deprecate `ActiveRecord::Callbacks::CALLBACKS`.

    The constant has been outdated for a long time. It is missing several
    transaction related callbacks that have been added over the years:

    * `before_commit`
    * `after_save_commit`
    * `after_create_commit`
    * `after_update_commit`
    * `after_destroy_commit`

    Anything driven off the constant silently skips those callbacks, so it is
    deprecated with no replacement.

    *Ryuta Kamizono*

*   Deprecate `supports_datetime_with_precision?`.

    The check existed for MySQL 5.5 and older, which had no sub-second
    precision on `DATETIME`, `TIME` and `TIMESTAMP` columns. Every database
    Active Record supports now has it, so the method always returns true and
    no longer guards anything.

    *Ryuta Kamizono*

*   Read PostgreSQL indexes and constraints from the table an unqualified name resolves to.

    `indexes`, `foreign_keys`, `check_constraints`, `unique_constraints` and
    `exclusion_constraints` matched a name against every schema on the search
    path, so a name carried by two schemas came back with both tables' indexes
    and constraints. They now resolve the name the way `::regclass` does, as
    `primary_keys` and `table_options` already did.

    *Ryuta Kamizono*

*   Active Record schema caches can now be dumped in JSON format.

    Enabled by configuring `schema_cache_path` with a path ending in `.json`,
    it is noticeably faster than the existing YAML and Marshal based dumpers.

    *Iliana Hadzhiatanasova*

*   Fix PostgreSQL primary key introspection for covering indexes.

    `pg_index.indkey` includes non-key columns added with `INCLUDE`. Primary
    keys are now read from `pg_constraint.conkey`, so those columns remain
    writable during bulk upserts.

    *Aleksandar Maksimovic*

*   Re-enable PostgreSQL triggers when the block given to `disable_referential_integrity` raises.

    On PostgreSQL versions without `NOT ENFORCED` constraints (before 18.4), the
    adapter ran `ENABLE TRIGGER ALL` only after the block returned. When the block
    raised outside of a transaction, every foreign key in the database stayed
    disabled for all later connections.

    *Lucas Guedes*

*   Add `error_verbosity` support to the PostgreSQL adapter's `database.yml` configuration.

    Sets the connection's error verbosity via `PG::Connection#set_error_verbosity`,
    controlling whether `DETAIL`, `HINT`, and `CONTEXT` fields are included on
    raised errors. This is useful to keep values echoed back by Postgres in the
    `DETAIL` field of unique/foreign-key violations (which can contain PII) out
    of exception messages and, from there, out of error trackers and logs.

        production:
          adapter: postgresql
          error_verbosity: <%= PG::PQERRORS_TERSE %>

    *Florent Beaurain*

*   Avoid unnecessary association preloader queries for nil foreign keys when
    the foreign key and association primary key have different types.

    *Thrwat Elmoselhi*

*   Avoid a redundant join when the scope of a `has_many :through` association
    joins an association that the through chain already joins.

    Given a scope such as `-> { joins(:post) }` on the through association, the
    same table was joined twice: once by the chain and once by the scope. Only
    `belongs_to` and `has_one` joins are dropped, since removing a collection
    join would change the number of rows the query returns.

    *David Paluy*

*   Add `config.active_record.shuffle_unordered_selects`.

    When enabled, Active Record shuffles the rows of every `SELECT` it generates
    that has no `ORDER BY` clause. The order of such a query is not specified, so
    this surfaces code and tests that accidentally depend on the order a given
    database happens to return today. Queries written as raw SQL strings are left
    untouched.

    This is best effort: the shuffle applies where Active Record still has the
    Arel to recognise the query by, which leaves out association loading, `find`
    and `find_by`, since those are served from a precompiled SQL string by
    `ActiveRecord::StatementCache`. Rows are shuffled after the database returns
    them, so queries ending in `LIMIT 1` (`take`, `pick`, `has_one`) are
    unaffected, and a query that has an `ORDER BY` is never shuffled even when
    that ordering is not a total order.

    Intended for the test or development environments. Disabled by default.

        # config/environments/test.rb
        config.active_record.shuffle_unordered_selects = true

    *viralpraxis*

*   Add `config.active_record.schema_ignored_tables` to exclude tables from both the
    schema cache and the schema file.

    ```ruby
    config.active_record.schema_ignored_tables = [/^_/]
    ```

    `config.active_record.schema_cache_ignored_tables` and
    `ActiveRecord::SchemaDumper.ignore_tables` are deprecated in its favor.

    Tables are matched against their real name in the database, including
    `table_name_prefix` and `table_name_suffix`. This is a breaking change for
    `ActiveRecord::SchemaDumper.ignore_tables`, which previously matched against
    the name with the prefix and suffix removed:

    ```ruby
    # With `table_name_prefix = "omg_"`, to ignore the `omg_cats` table:
    config.active_record.schema_ignored_tables = ["omg_cats"] # before: ["cats"]
    ```

    *Eduardo Carvalho*

*   Add query predicate expressions for Active Record types.

    Types can include `ActiveRecord::Type::QueryPredicates` to define the SQL
    expression through which query predicates compare stored attributes and
    serialized query values. Ordering sorts through the same expression.

    *Kir Shatrov*, *Jean-Samuel Aubry-Guzzi*, *Matthew Draper*

*   Deprecate `ActiveRecord::Relation#uniq!`.

    The method was added in Rails 6.1 (#39358) as part of the migration path
    toward Rails 7.0's default deduplication of multi-value query methods.
    Deduplication has been applied automatically since Rails 7.0, so
    `uniq!` no longer has a purpose and will be removed in Rails 8.3.

    *Ryuta Kamizono*

*   Apply `all_queries: true` default scopes consistently across counter caches,
    uniqueness validations, fixture lookups, and record reloads, while those
    operations continue to bypass ordinary default scopes.

    *Andrew Novoselac* and *Matthew Draper*

*   Fix clearing an association whose foreign key is a subset of the
    referencing record's primary key. This affected `belongs_to` associations
    with composite foreign keys, and `has_one` associations with either scalar
    or composite foreign keys.

    Previously, assigning `nil` preserved every foreign key column in these
    cases. Shared columns are now preserved only when the foreign key has
    another column that can be nulled instead.

    *Matthew Draper*

*   `ActiveRecord::Relation#update` and `#update!` no longer escape the relation
    when given ids.

    Passing ids used to delegate to the model class, which looks the records up
    with an unscoped `find`:

    ```ruby
    post.comments.update!(comment_id, body: "...") # could update any comment
    Comment.where(id: 1).update!(2, body: "...")   # updated comment 2
    ```

    The records are now looked up through the relation, so an id outside of it
    raises `ActiveRecord::RecordNotFound` before anything is written. This makes
    `update`/`update!` consistent with `update_all`, `#delete` and `#destroy`,
    which have always been scoped, and with `update(:all, ...)`, which was
    already scoped.

    *Jean Mendonça*

*   Let the schema readers answer for many tables at once.

    `columns`, `indexes`, `primary_keys`, `foreign_keys`, `table_options`,
    `check_constraints`, `exclusion_constraints` and `unique_constraints` now accept
    a list of tables and answer for all of them at once:

    ```ruby
    connection.indexes(:users)            # => [IndexDefinition, ...]
    connection.indexes([:users, :posts])  # => { "users" => [...], "posts" => [...] }
    ```

    Adapters that can read a kind of metadata for many tables in one query do so, a
    schema at a time: MySQL and MariaDB read columns from
    `information_schema.columns`, PostgreSQL filters the queries it already used by a
    list of tables, and SQLite joins the table valued form of its pragmas to a list of
    names. Only `table_options` on MySQL and MariaDB is still read a table at a time,
    because `SHOW CREATE TABLE` is the only place they report it.

    Schema dumping asked about each table separately, which meant the number of
    round trips grew with the size of the schema: columns, primary keys, indexes,
    foreign keys and constraints each cost one statement per table, and MySQL spent
    another `SHOW TABLE STATUS` per table just to read a collation. It now reads each
    kind in one query for the tables it is about to dump. On a schema with a few
    thousand tables that removes about 70% of the statements a dump issues, and the
    output is unchanged.

    An empty list reads nothing, without querying. A blank table name no longer
    raises `ArgumentError`: MySQL was the only adapter that did, and only from
    `foreign_keys` and `primary_keys`. On PostgreSQL, `primary_keys` for a table
    that does not exist now returns `[]` instead of raising
    `ActiveRecord::StatementInvalid`.

    Reading collations from `information_schema` also fixes MySQL looking them up
    with a `LIKE` pattern, where a table name containing `_` or `%` could match a
    different table.

    *Ngan Pham*

*   The database selector middleware treats HTTP QUERY requests
    ([RFC 10008](https://www.rfc-editor.org/rfc/rfc10008)) as reads, routing
    them to the replica like GET and HEAD, subject to the same
    recent-write-window primary fallback.

    *Jeremy Daer*

*   Fix performance regression in `method_missing` for virtual SELECT alias
    attributes.

    Fixes #57183.

    *Hammad Khan*

*   Deprecate `ActiveRecord::ConnectionAdapters::DatabaseStatements#create`
    in favor of `#insert`.

    `create` was an alias of `insert`, but it reads like a DDL statement
    (compare `create_table`, `create_database`) rather than the SQL `INSERT`
    it actually performs. Use `insert` directly instead.

    *Ryuta Kamizono*

*   Use bind parameters for array-form arguments in `find_by_sql` and
    `count_by_sql`, matching the `where` behavior the API doc already
    claimed.

    *Ryuta Kamizono*

*   Append `TRADITIONAL` instead of `STRICT_ALL_TABLES` to MySQL's `sql_mode`
    by default.

    On environments whose global `sql_mode` is empty — most notably Amazon
    RDS and Aurora MySQL default parameter groups — appending only
    `STRICT_ALL_TABLES` leaves out `NO_ZERO_IN_DATE`, `NO_ZERO_DATE`, and
    `ERROR_FOR_DIVISION_BY_ZERO`, which MySQL 5.7+ has otherwise made part
    of its own default. Appending `TRADITIONAL` closes the gap.

    Reproducing the previous behavior is possible via
    `variables: { sql_mode: "STRICT_ALL_TABLES" }` in `database.yml`.

    *Ryuta Kamizono*

*   Change the shape of `ActiveRecord::Migration::CommandRecorder#commands`.

    Each recorded migration command is now stored as
    `[cmd, args, kwargs, block]` (4-element) instead of
    `[cmd, args, block]` (3-element) with kwargs bundled into a trailing
    hash inside `args`. Code that inspects `recorder.commands` directly
    needs to adapt to the new tuple shape.

    *Ryuta Kamizono*

*   Fix `pluck` ignoring records assigned to a new record's association.

    ```ruby
    # Before
    post = Post.new
    post.tags = [Tag.create!(name: "ruby")]

    post.tags.pluck(:name) # => []
    post.save!
    post.tags.pluck(:name) # => ["ruby"]

    # After
    post = Post.new
    post.tags = [Tag.create!(name: "ruby")]

    post.tags.pluck(:name) # => ["ruby"]
    ```

    *Donal McBreen*

*   Restore `alias_attribute` support in associations.

    Since Rails 4.2, association reads have bypassed the public
    `read_attribute` in favor of an internal fast path that skips
    alias resolution. An `alias_attribute` on the owner's foreign key
    or on the target's primary key was silently ignored; production
    applications worked around this by overriding `_read_attribute`
    itself.

    The performance gap that justified the bypass has since closed
    enough that association FK/PK reads and writes can go through the
    public methods again — and `alias_attribute` declarations are now
    honored.

    *Ryuta Kamizono*

*   Deprecate `write_attribute(:id, value)` writing to the primary key.

    `read_attribute(:id)` was deprecated in Rails 7.1 and removed in
    Rails 7.2 to make `:id` refer to the `id` column, not the primary
    key. Apply the same deprecation to `write_attribute`; use `#id=` on
    a model whose primary key is not named `id`.

    *Ryuta Kamizono*

*   Make `ActiveRecord::Migration::CommandRecorder#record` and
    `#inverse_of` private.

    These are internal APIs. Callers should use the public migration
    methods (`create_table`, `add_column`, etc.) directly to record
    commands, and combine them with `revert` to record inverted commands.

    *Ryuta Kamizono*

*   Deprecate passing `binds` to `#insert`, `#update`, and `#delete` on
    `ActiveRecord::ConnectionAdapters::DatabaseStatements`.

    The `binds` positional was restored in #29944 to keep raw-SQL callers
    working after bind parameters moved into the Arel AST. Now that
    `Arel.sql(sql_with_placeholders, *binds)` wraps SQL and its binds
    together as an `Arel::Nodes::BoundSqlLiteral` — the same idiom
    `Model.where("... = ?", value)` already uses — the separate positional
    is no longer needed:

    ```ruby
    # Before
    connection.insert("INSERT INTO topics (title) VALUES (?)", nil, nil, nil, nil, ["hello"])
    connection.update("UPDATE topics SET title = ? WHERE id = 1", nil, ["hi"])
    connection.delete("DELETE FROM topics WHERE id = ?", nil, [1])

    # After
    connection.insert(Arel.sql("INSERT INTO topics (title) VALUES (?)", "hello"))
    connection.update(Arel.sql("UPDATE topics SET title = ? WHERE id = 1", "hi"))
    connection.delete(Arel.sql("DELETE FROM topics WHERE id = ?", 1))
    ```

    *Ryuta Kamizono*

*   Deprecate the `pk`, `id_value`, and `sequence_name` positional arguments to
    `ActiveRecord::ConnectionAdapters::DatabaseStatements#insert`.

    * `pk` — pass `returning:` instead. `insert(arel, name, "id")` becomes
      `insert(arel, name, returning: "id")` (still a single value return).

    * `id_value` — the caller usually already knows this value and can use it
      directly rather than reading it back from `insert`'s return value.

    * `sequence_name` — only used by PostgreSQL's `use_insert_returning?`
      currval fallback, which is deprecated on its own.

    *Ryuta Kamizono*

*   Allow for prepared statements to remain enabled with query logs tags.

    To keep prepared_statements enabled in conjunction with query log tags,
    `config.active_record.disable_prepared_statements = false`.

    *Brad Schrag*

*   Improve bind parameter rendering for casted binds in SQL logs and EXPLAIN output.

    Queries built with casted binds (an array of values instead of
    `ActiveModel::Attribute`s) previously rendered the position as `nil`:

    ```
    SELECT * FROM topics WHERE title = $1  [[nil, "abcd"]]
    ```

    They now render the position as a numbered parameter marker:

    ```
    SELECT * FROM topics WHERE title = $1  [["$1", "abcd"]]
    ```

    *Ryuta Kamizono*

*   Deprecate passing `binds` to
    `ActiveRecord::ConnectionAdapters::DatabaseStatements#to_sql`.

    The argument has been unused since bind parameters were moved into the
    Arel AST in Rails 5.2 (rails/rails@213796fb49). `to_sql(arel)` returns
    the same SQL regardless of what is passed as `binds`.

    *Ryuta Kamizono*

*   Deprecate `ActiveRecord::ConnectionAdapters::TransactionState#fully_committed?`,
    `#fully_rolledback?`, `#fully_completed?`, and `#nullify!`.

    These methods are no longer used by the framework. Use `#committed?`,
    `#rolledback?`, and `#completed?` to inspect the transaction state instead.

    *Kenta Ishizaki*

*   Bump the minimum supported SQLite version to 3.35.0.

    SQLite 3.35.0 introduced the `RETURNING` clause, which the SQLite3 adapter
    has depended on since Rails 7.1 (#49290) for reading auto-populated columns
    such as the primary key after `INSERT`. Older SQLite versions have been
    silently broken since then; make the requirement explicit.

    *Ryuta Kamizono*

*   Deprecate the `insert_returning` option in PostgreSQL database
    configurations, and the `PostgreSQLAdapter#use_insert_returning?` method.

    The option only affected single-row INSERT statements. Other paths such
    as `insert_all`, `upsert_all`, and RETURNING for `update` already use
    RETURNING when the database supports it, so the option cannot fully
    disable RETURNING and has become vestigial.

    `insert_returning: false` was originally added in #5698 to support
    trigger-based partitioning tables where a `BEFORE INSERT` trigger
    makes `RETURNING` yield no rows. Use `prefetch_primary_key?` (also
    used by the Oracle enhanced adapter) — which issues `SELECT nextval`
    before the INSERT — as a replacement.

    *Ryuta Kamizono*

*   Remove unused `rest` parameter from merge and merge!

    *Aaron Patterson*

*   Support dumping `schema_migrations` in `db/schema.rb`.

    When the new `ActiveRecord.dump_schema_migrations` flag is true, `:ruby`
    schema dumps include the versions recorded in the `schema_migrations` table,
    and the `ActiveRecord::Schema.define` call is made with no arguments.

    Rails applications have `config.active_record.dump_schema_migrations` too,
    which can be overridden per database, using the new `dump_schema_migrations`
    database configuration option.

    Versions are ordered by their reversed strings by default, to help avoid
    merge conflicts, but `dump_schema_migrations_sort_by` gives you a way to
    customize this.

    `ActiveRecord.dump_schema_migrations` is false by default.

    *Xavier Noria*

*   Only use multi statement for `SET TRANSACTION ISOLATION LEVEL; BEGIN` if
    MySQL connection is configured to use multi statement.

    *Eliseu Daroit*, *Hartley McGuire*, *Matthew Draper*

*   `connected_to_all_shards` now raises `ArgumentError` when called on a model
    that is not connected to any shards, rather than silently doing nothing.

    *Eileen M. Alayce*

*   Honor foreign key names on SQLite3.

    SQLite3 did not read foreign key names, so `remove_foreign_key(name:)`
    removed an arbitrary foreign key rather than the named one, and custom
    names were lost when a later schema change rebuilt the table or the
    schema was dumped. Names are now honored, matching the other adapters.

    *Kenta Ishizaki*

*   Honor `if_not_exists:` in SQLite3 `add_check_constraint` and `add_foreign_key`.

    *Kenta Ishizaki*

*   Fix MySQL `POINT` and `MULTIPOINT` columns being misreported as integer columns.

    Both type names contain the substring "int", so they matched the generic
    `%r(int)i` rule in the abstract adapter's type map and came back with
    `type: :integer`, instead of being treated as an unknown type like the
    other spatial types (`GEOMETRY`, `POLYGON`, `LINESTRING`, ...).

    *Ryosuke Okazuka*

*   Report PostgreSQL default timestamp and time precision as 6.

    Bare PostgreSQL `timestamp` and `time` columns now use their effective
    microsecond precision in Active Record type metadata, matching the
    database's persisted precision.

    *Adrianna Chang*

*   Fix inverse association matching for `has_many` and `has_one` associations
    with association-specific composite primary keys.

    *Hugo Vacher*

*   Support polymorphic associations with custom primary keys through `:inverse_of`.

    When using polymorphic associations with `:inverse_of`, ActiveRecord now respects
    custom `:primary_key` options defined on the inverse association. This allows
    different associated models to use different primary key columns.

    ```ruby
    class Post < ActiveRecord::Base
      has_many :comments, as: :commentable, primary_key: :uuid
    end

    class Article < ActiveRecord::Base
      has_many :comments, as: :commentable, primary_key: :slug
    end

    class Comment < ActiveRecord::Base
      belongs_to :commentable, polymorphic: true, inverse_of: :comments
    end

    post = Post.create!(uuid: "post-uuid-123")
    comment = Comment.new(content: "Great post!")
    comment.commentable = post  # This now correctly uses :uuid as the foreign key
    comment.save!
    comment.commentable_id # => "post-uuid-123" (not the post.id)

    article = Article.create!(slug: "article-slug-456")
    comment = Comment.new(content: "Nice article!")
    comment.commentable = article  # This now correctly uses :slug as the foreign key
    comment.save!
    comment.commentable_id # => "article-slug-456" (not the article.id)
    ```

    *Ryuta Kamizono*

*   Make `ActiveRecord::Base.primary_key` inheritable.

    Previously setting `primary_key` on a model wouldn't impact child
    classes. Now the property is inherited by subclasses as well.

    ``` ruby
    class AbstractShardedModel < ApplicationRecord
        self.abstract_class = true
        self.primary_key = ["tenant_id", "id"]
    end

    class Invoice < AbstractShardedModel
    end

    Invoice.primary_key # => ["tenant_id", "id"]
    ```

    *Iliana Hadzhiatanasova*

*   Fix `has_many` and `has_one` associations on a new record returning an empty
    result when the owner has a composite primary key, even when every primary
    key column is populated.

    *Jean-Samuel Aubry-Guzzi*

*   Fix `increment!` / `decrement!` on models with query constraints to include
    every query constraint column in the counter update.

    *Jean-Samuel Aubry-Guzzi*

*   Fix bug with reloading models with all-queries default scopes. The previous
    implementation allowed non-all-queries on the current scope to leak into
    the scope used for reloading.

    *Andrew Novoselac* and *Matthew Draper*

*   `insert!` now accepts the `:unique_by` option, consistent with `insert`.

    *Kenta Ishizaki*

*   Fix reading a `store_accessor` on a `NULL` structured column (`json`, `jsonb`,
    or `hstore`) marking the record as changed and overwriting the `NULL` with an
    empty hash on the next save.

    *Kenta Ishizaki*

*   Fix `update_all` corrupting the optimistic locking column when it is set
    through an `alias_attribute`.

    *Kenta Ishizaki*

*   Fix `serialize` with `coder: ActiveRecord::Coders::JSON` silently double-encoding
    a native `json`/`jsonb` column.

    *Kenta Ishizaki*

*   Fix `update_all` / `delete_all` ignoring `group` and `having`, updating or
    deleting every row in the table instead of only the rows that satisfy the
    `HAVING` clause.

    *Kenta Ishizaki*

*   Fix `ActiveRecord::Relation#cache_key` / `cache_version` for a loaded collection
    containing a record without a timestamp.

    *Kenta Ishizaki*

*   Fix `ActiveRecord::MessagePack` serialization raising `NoMethodError`
    for any record with a populated `time` column, which made such records
    uncacheable through the MessagePack cache serializer.

    *Kenta Ishizaki*

*   Fix replacing or clearing a polymorphic `has_one` leaving a stale type column
    on the removed record.

    *Kenta Ishizaki*

*   Add `sql_notifications` connection configuration option to disable SQL
    notifications for specific database connections.

    Libraries like Solid Cache and Solid Queue that use separate database
    connections via `connects_to` can suppress internal SQL notification
    overhead by setting `sql_notifications: false` in `database.yml`:

    ```yaml
    cache:
      adapter: postgresql
      database: myapp_cache
      sql_notifications: false
    ```

    *Rosa Gutierrez*

*   Allow query log tags to be configured per connection pool.

    Several query log tag settings can be overridden per pool with a `query_log_tags`
    key in a `database.yml` entry. Its `format` and `prepend_comment` options override
    the global `config.active_record.query_log_tags_format` and
    `config.active_record.query_log_tags_prepend_comment`, so different databases can
    emit `:legacy` or `:sqlcommenter` comments and prepend or append them. Setting
    `query_log_tags` to `false` instead opts a pool out of tagging entirely, even when
    tags are enabled globally.

    ```yaml
    production:
      primary:
        database: primary
      analytics:
        database: analytics
        query_log_tags:
          format: sqlcommenter
          prepend_comment: false
      replica:
        database: replica
        replica: true
        query_log_tags: false
    ```

    *Hartley McGuire*

*   Fix `update_attribute`/`update_attribute!` to raise for a readonly attribute referenced by an alias.

    *Kenta Ishizaki*

*   Fix `reset_column_sequences!` for tables in quoted schemas.

    *Kenta Ishizaki*

*   Fix `accepts_nested_attributes_for` `:limit` miscounting a single-record hash.

    *Kenta Ishizaki*

*   Fix `rename_index` to preserve a partial index's `WHERE` for SQLite and older MySQL/MariaDB versions.

    *Kenta Ishizaki*

*   Fix PostgreSQL `foreign_keys` returning a corrupted `to_table` for a foreign key
    that references a table in a quoted schema.

    *Kenta Ishizaki*

*   Fix grouped calculations (e.g. `count`) grouped by a `belongs_to` association
    that points to a composite primary key model.

    `Book.group(:order).count`, where `Book belongs_to :order` and `Order` has a
    composite primary key, raised `ArgumentError: Expected corresponding value
    for ["shop_id", "id"] to be an Array`. The grouped result is now keyed by the
    associated records as it already is for single-column keys.

    *Kenta Ishizaki*

*   Fix `has_many`/`has_one :through` associations with `disable_joins: true`
    silently returning an empty result when the source points to a composite
    primary key model.

    *Kenta Ishizaki*

*   Fix collection association `ids=` writers (e.g. `author.book_ids=`) raising
    `ActiveRecord::RecordNotFound` for existing records when a composite primary
    key model is assigned string ids (the shape ids take from request params).

    Each id component is now cast against its own column type, instead of casting
    the whole tuple against an array of column names, which `type_for_attribute`
    can't resolve to a real type (so the cast was a no-op and the string ids
    never matched the loaded records).

    *Kenta Ishizaki*

*   Fix `find` with multiple composite primary key ids passed as strings
    silently returning `[]`.

    `Model.find([["1", "10"], ["1", "20"]])` (the shape ids take when they come
    from request parameters) returned an empty array instead of the records and
    without raising `RecordNotFound`. The ids were cast against the array of key
    column names as a whole — which is a no-op — so the string tuples never
    compared equal to the records' integer ids when ordering the result. Each
    component is now cast against its own column type, matching the documented
    coercion already performed for single-column keys.

    *Kenta Ishizaki*

*   Fix PostgreSQL `daterange` / `tsrange` / `tstzrange` schema dump producing
    invalid Ruby.

    The schema dumper used to render range defaults via `Range#inspect`, which
    falls back to `Date#inspect` / `Time#inspect` for the bounds. The resulting
    `schema.rb` literal (for example `default: Mon, 01 Jan 2024..Wed, 01 Jan 2025`)
    raised a `SyntaxError` on `db:schema:load`. The bounds are now rendered via
    the subtype's `type_cast_for_schema`, so date and timestamp range defaults
    round-trip through `schema.rb` like any other column.

    *Kenta Ishizaki*

*   Respect `schema_search_path` on `rails dbconsole` for PostgreSQL.

    *Gabriel Sobrinho*

*   Preserve IPv6 prefix when dumping PostgreSQL `cidr` / `inet` defaults to `schema.rb`.

    The schema dumper used to omit the prefix whenever it equaled `/32`, which
    is the full mask for IPv4 but not for IPv6. As a result, an IPv6 default
    such as `"::/32"` was written as `"::"` in `schema.rb` and reloaded as
    `::/128`, silently dropping the subnet information. The prefix is now only
    omitted when it covers the full address (`/32` for IPv4, `/128` for IPv6).

    *Kenta Ishizaki*

*   Fix deadlock when pool-less connection materializes while fetching database
    server version.

    *Hartley McGuire*

*   Add `#fallback_order` and the `fallback_order:` association option to order
    records when the relation has no explicit order.

    This extends the functionality offered by `#implicit_order_column` to scopes and associations.

    Usage:

    ```ruby
    class Post < ApplicationRecord
      has_many :comments, fallback_order: :likes
      # .. or ..
      has_many :comments, -> { fallback_order(:likes) }
    end

    post = Post.first

    post.comments # comments ordered by `likes`
    post.comments.order(:created_at) # comments ordered by `created_at`
    ```

    *Dan Ungureanu*

*   Raise `ActiveRecord::MultiparameterAssignmentErrors` instead of `NoMethodError`
    when assigning a malformed multiparameter attribute name.

    A key routed to the multiparameter code path but missing a closing parenthesis
    (e.g. `"written_on("`) used to crash with `NoMethodError: undefined method
    'first' for nil` inside `find_parameter_position`. It now raises the same
    `MultiparameterAssignmentErrors` already used for other invalid multiparameter
    input, so callers can rescue a single documented error class.

    *Kenta Ishizaki*

*   Include the list of valid values in the `ArgumentError` raised when assigning
    an invalid value to an enum attribute.

    ```ruby
    Book.new(status: "bogus")
    # ArgumentError: "bogus" is not a valid status. Valid values are: "proposed", "written", "published"
    ```

    *Hammad Khan*

*   Include the mismatched keys in the error raised by `insert_all` / `upsert_all`
    when the inserted objects have inconsistent attributes.

    ```ruby
    Book.insert_all [{ name: "Rework", author_id: 1 }, { name: "Remote", author_id: 1, isbn: "x" }]
    # ArgumentError: All objects being inserted must have the same keys (extra: [:isbn])
    ```

    *Hammad Khan*

*   Allow `create_join_table` to accept a primary key.

    This is useful for databases like PostgreSQL where logical replication requires primary
    keys on all tables.

    ```ruby
    create_join_table :assemblies, :parts, primary_key: [:assembly_id, :part_id]
    ```

    This generates a join table with a composite primary key on both foreign key columns.

    *Genadi Samokovarov*

*   Fix Active Record Pool Reaper thread leak after `Parallelization#shutdown`.

    After parallelized test runs, the parent process leaked the Active Record Pool
    Reaper thread, holding open connection pools and file descriptors for up to
    `reaping_frequency` seconds (or indefinitely if never reaped).

    Three fixes: `Parallelization#shutdown` now calls `run_cleanup_hooks`;
    Active Record registers a cleanup hook that discards all connection pools; and
    `ConnectionPool#discard!` now calls `Reaper.discard_pool`, which immediately
    kills and joins the reaper thread when no pools remain at that frequency.

    *Ruy Rocha*

*   Reset `lock_version` after a nested savepoint rollback.

    When a record was saved inside a `transaction(requires_new: true)` block
    that later rolled back, the in-memory `lock_version` was left at the
    incremented value while the database row was reverted by the savepoint.
    Saving the same instance again raised `ActiveRecord::StaleObjectError`
    because the WHERE clause used the bumped value that no longer existed in
    the database.

    Restore the locking column from the snapshot on savepoint rollback in
    addition to the outermost transaction rollback handled in #57363.

    *Kenta Ishizaki*

*   Fix duplicate `WHERE` conditions in `create_or_find_by`.

    When `create_or_find_by` catches a `RecordNotUnique` error and retries the query, it now uses `rewhere` and `take!` to prevent duplicating existing scope conditions.

    *Yavor Dashev*

*   Allow to pass array values to `in_order_of`

    Passing arrays allows to group records and order those groups with another query:

    ```rb
    Posts
      .in_order_of(:state, [[:published, :canceled], :archived])
      .order(created_at: :desc)
    # =>
    # SELECT "posts".* FROM "posts" WHERE "posts"."state" IN (1, 2, 3)
    # ORDER BY CASE
    #   WHEN "posts"."state" IN (1, 2) THEN 1
    #   WHEN "posts"."state" = 3 THEN 2
    #  END ASC, "posts"."created_at" DESC
    ```

    *Markus Doits*

*   On PostgreSQL 18.4+, `disable_referential_integrity` uses `NOT ENFORCED`/`ENFORCED`
    instead of `DISABLE TRIGGER ALL`/`ENABLE TRIGGER ALL`, requiring only table ownership
    rather than superuser privileges. Only currently `ENFORCED` foreign keys are toggled;
    intentionally `NOT ENFORCED` foreign keys are left unchanged.

    Unlike `ENABLE TRIGGER ALL`, restoring `ENFORCED` checks existing rows against the
    constraint, so FK violations raise `ActiveRecord::InvalidForeignKey` rather than
    `RuntimeError`. The toggle and restore run in a single transaction so a restoration
    failure rolls back the initial `NOT ENFORCED` toggle too — preventing originally-
    `ENFORCED` constraints from being left in a `NOT ENFORCED` state indistinguishable
    from intentional ones.

    Fixtures sharing FK relationships must be passed together to
    `FixtureSet.create_fixtures` to ensure all referenced rows are present when
    enforcement is restored.

    `check_all_foreign_keys_valid!` revalidates foreign keys with the same
    `NOT ENFORCED`/`ENFORCED` toggle on PostgreSQL 18.4+, likewise requiring only
    table ownership rather than superuser privileges. Intentionally `NOT ENFORCED`
    constraints are left unchecked.

    Unlike `SET CONSTRAINTS ALL DEFERRED` (the approach attempted in rails/rails#27636
    and reverted), `NOT ENFORCED` also suppresses referential actions such as
    `ON DELETE CASCADE`, `SET NULL`, and `SET DEFAULT`.

    *Yasuo Honda*

*   Add `exclusion_constraint_exists?` and `unique_constraint_exists?` helpers

    *fatkodima*

*   Add `enforced:` option to `add_foreign_key` and `change_foreign_key` for PostgreSQL 18.4+.

    `NOT ENFORCED` foreign keys are available since PostgreSQL 18.0, but `DEFERRABLE`
    was lost on them until 18.4 ("Fix loss of deferrability of foreign-key triggers",
    https://www.postgresql.org/docs/release/18.4/). Rails therefore requires PostgreSQL
    18.4 or later for this feature.

    When `enforced: false` is passed to `add_foreign_key`, the constraint is created as `NOT ENFORCED`,
    meaning PostgreSQL skips referential integrity checks during DML.
    PostgreSQL marks `NOT ENFORCED` constraints as `NOT VALID` internally (and `VALIDATE CONSTRAINT`
    does not apply to them), so the schema dumper outputs both
    `enforced: false` and `validate: false`.

    `change_foreign_key` toggles the enforced status of an existing foreign key. Without
    this method, users would need to issue raw `ALTER TABLE ... ALTER CONSTRAINT` SQL
    to disable enforcement temporarily (e.g., for bulk DML that loads the referenced
    and referencing tables in arbitrary order) and then re-enable it.

    ```ruby
    add_foreign_key :articles, :authors, enforced: false
    # => ALTER TABLE "articles" ADD CONSTRAINT ... FOREIGN KEY ("author_id") REFERENCES "authors" ("id") NOT ENFORCED

    change_foreign_key :articles, :authors, enforced: true
    # => ALTER TABLE "articles" ALTER CONSTRAINT "fk_rails_..." ENFORCED

    change_foreign_key :articles, :authors, enforced: false
    # => ALTER TABLE "articles" ALTER CONSTRAINT "fk_rails_..." NOT ENFORCED
    ```

    *Yasuo Honda*

*   Expose `cursor`, `order` and `use_ranges` attributes for `BatchEnumerator`

    *fatkodima*

*   Fix `ActiveRecord::QueryMethods#in_order_of` when passing an out-of-range Integer

    To match the behavior of the `Enumerable` version, `in_order_of` now ignores an out-of-range Integer.

    *tejanium*

*   Revert alphabetical sorting of table columns inside `schema.rb`.

    Alphabetical sorting of table columns inside the schema creates improper production tables when using `db:prepare`.

    *Bert McCutchen*

*   Deprecated `ActiveRecord::ConnectionAdapters::Column#auto_populated?` in favor of
    `auto_populated_on_insert?`

    *Rafael Mendonça França*

*   Reload virtual columns on update in PostgreSQL

    Automatically reload virtual columns on `update` when using PostgreSQL. This is done by issuing a single
    UPDATE query that includes a RETURNING clause.

    Given a `Post` model represented by the following schema:

    ```ruby
    create_table :posts do |t|
      t.integer :upvotes_count
      t.integer :downvotes_count
      t.virtual :total_votes_count, type: :integer, as: "upvotes_count + downvotes_count", stored: true
    end
    ```

    `total_votes_count` will reflect the sum of upvotes and downvotes after `update` is successfully called.
    Prior to this change calling `reload` would have been necessary to obtain the new value calculated by
    the database.

    ```ruby
    post = Post.find(1)
    post.update(upvotes_count: 2, downvotes_count: 2)
    # Calling `post.reload` no longer necessary
    post.total_votes => 4
    ```

    *Alex Baldwin*

*   Reset the optimistic locking column when a transaction is rolled back.

    Previously, when a record with optimistic locking was successfully saved
    inside a transaction that later rolled back, the in-memory `lock_version`
    was left at the incremented value while the database row was reverted to
    the previous one. Saving the same instance again then raised
    `ActiveRecord::StaleObjectError` because the WHERE clause used the
    incremented value that no longer existed in the database.

    The locking column is now restored from the snapshot taken at the start
    of the transaction, so retrying a save on the same record after a
    rollback works without an explicit `reload`.

    *Kenta Ishizaki*

*   Fix handling of expressions in array syntax for `add_index`.

    This change allows passing expressions in array syntax for `add_index` method.
    For example, `add_index :users, [ "lower(email)" ]` now works the same as
    `add_index :users, "lower(email)"`.

    ```ruby
    # This now works properly:
    add_index :users, [ "lower(email)" ]

    # As does this:
    add_index :users, [ "lower(email)", :status ]
    ```

    *Alexandre Camillo*

*   Fix `strict_loading` violations ignored when using `pluck`

    *Johnson Chan*

*   Move the defaulting of `prevent_writes` to `true` when using the `reading` role into the parameters
    of the role switching methods, and raise an `ArgumentError` if `prevent_writes: false` is provided
    with the `reading` role.

    *Joshua Young*

*   Fix incorrect callback execution order when `config.active_record.run_after_transaction_callbacks_in_order_defined = true`
    and using `after_commit` and `after_rollback` callbacks with `prepend: true`.

    *Joshua Young*

*   Accept encryption credentials as ENV

    Taking advantage of Rails.apps.creds (#56455), the `primary_key`, `deterministic_key` and
    `key_derivation_salt` required by ActiveRecord::Encryption can now also be provided through
    environment variables named `ACTIVE_RECORD_ENCRYPTION__PRIMARY_KEY`,
    `ACTIVE_RECORD_ENCRYPTION__DETERMINISTIC_KEY`, `ACTIVE_RECORD_ENCRYPTION__KEY_DERIVATION_SALT`.

    *Claudio Baccigalupo*

*   Treat `nil` values as `""` during multi-parameter attribute assignment

    ```ruby
    topic = Topic.where.not(last_read: nil).first
    topic.attributes = { "last_read(1i)" => nil, "last_read(2i)" => nil, "last_read(3i)" => nil }
    topic.last_read # => nil
    ```

    *Sean Doyle*

*   Include record ID in error when uniqueness validation fails

    When a uniqueness validation fails, the `errors.details` hash for the attribute
    now includes an `:existing_id` key, holding the ID of the record that caused
    the conflict.

    ```ruby
    # Before
    errors.details[:name]
    # => [{error: :taken, value: "John Doe"}]

    # After
    errors.details[:name]
    # => [{error: :taken, value: "John Doe", existing_id: 123}]
    ```

    *Bruno Vicenzo*

*   Bump the minimum PostgreSQL version to 10.0.

    As part of this change, `supports_pgcrypto_uuid?` is deprecated because
    `pgcrypto` provides `gen_random_uuid()` since PostgreSQL 9.4, which is
    below the new 10.0 minimum.

    *Yasuo Honda*

*   Let `add_column` raise `ArgumentError` if `:null` is set to a true value
    when defining a primary key.

    Primary keys get a `NOT NULL` constraint unconditionally. In particular,
    `null: true` was being ignored, thus not doing what the user specified.
    We should rather raise to let the user know the call is invalid.

    *Xavier Noria*

*   Deprecate the `schema_order` option in PostgreSQL database configurations.

    Use `schema_search_path` instead. The `schema_order` alias will be
    removed in Rails 8.3.

    *Eileen M. Alayce*

*   Deprecate the `strict` option in MySQL database configurations.

    The `strict` option for MySQL will be removed in Rails 8.3 because it is the default behavior.

    To change the default behavior of `strict`, use `variables: { sql_mode: "..." }` to configure `sql_mode` directly.


    `strict: false` can be replaced with `variables: { sql_mode: "" }`, and `strict: :default` can be replaced with `variables: { sql_mode: :default }`.

    *Eileen M. Alayce*

*   Allow configuring `SET` queriers for the PostgreSQL and MySQL adapters.

    Individual settings can be skipped by setting them to `false` in
    `database.yml`, which is useful when connecting through a load balancer or
    proxy that handles configuration:

    PostgreSQL example:

    ```yaml
    production:
      adapter: postgresql
      standard_conforming_strings: false
      intervalstyle: false
      min_messages: false
      schema_search_path: false
    ```

    MySQL example:

    ```yaml
    production:
      adapter: mysql2
      wait_timeout: false
      variables:
        sql_mode: false
    ```

    Also deprecates `set_standard_conforming_strings` — it is now handled
    automatically through the consolidated settings hash.

    *Eileen M. Alayce*, *Matthew Draper*

*   MySQL error 1046 (`ER_NO_DB_ERROR: No database selected`) is now retryable as a `ConnectionFailed` exception

    *Clay Harmon*

*   Batch SQL statements when creating tables to improve performance.

    *Andrew Novoselac*

*   Support PostgreSQL `RESET` on readonly queries.

    ```ruby
    ActiveRecord::Base.connected_to(role: :reading, prevent_writes: true) do
      ActiveRecord::Base.with_connection do |c|
        c.execute("SET statement_timeout = '7s'")
        # some queries
        c.execute("RESET statement_timeout")
        # => no longer raises ActiveRecord::ReadOnlyError
      end
    end
    ```

    *Francesco Rodriguez*

*   Add MySQL `lock:` option for `add_index`, `remove_index`, and ALTER TABLE
    column operations (`add_column`, `remove_column`, `change_column`, `rename_column`).

    Also extend `algorithm:` option support to ALTER TABLE column operations on MySQL.

    MySQL supports `ALGORITHM = {DEFAULT|COPY|INPLACE|INSTANT}` and
    `LOCK = {DEFAULT|NONE|SHARED|EXCLUSIVE}` to control how DDL operations
    are performed, enabling online schema changes without blocking reads or writes.

    ```ruby
    add_index :users, :email, algorithm: :inplace, lock: :none
    remove_index :users, :email, algorithm: :inplace, lock: :none
    add_column :users, :name, :string, algorithm: :instant
    change_column :users, :name, :string, null: false, algorithm: :inplace, lock: :none
    remove_column :users, :name, algorithm: :inplace, lock: :none
    rename_column :users, :name, :full_name, algorithm: :inplace, lock: :none
    ```

    *Dominik Darnel*

*   Avoid issuing a `ROLLBACK` statement following `TransactionRollbackError` during `COMMIT`.

    This prevents the unnecessary "WARNING: there is no transaction in progress" log spilled to stderr directly from libpq.

    *Sorah Fukumori*

*   Add `implicit_persistence_transaction` hook for customizing transaction behavior.

    A new protected method `implicit_persistence_transaction` has been added that wraps
    persistence operations (`save`, `destroy`, `touch`) in a transaction. This method can be
    overridden in models to customize transaction behavior, such as setting a specific isolation
    level or skipping transaction creation when one is already open.

    Example skipping transaction creation if one is already open:

    ```ruby
    class Account < ApplicationRecord
      private
        def implicit_persistence_transaction(connection, &block)
          if connection.transaction_open?
            yield
          else
            super
          end
        end
    end
    ```

    *Israel P Valverde*

*   Pass sql query to query log tags.

    ```ruby
    config.active_record.query_log_tags = [
      sql_length: ->(context) { context[:sql].length }
    ]
    ```

    *fatkodima*

*   Speedup `ActiveRecord::Migration.maintain_test_schema!` when using multiple databases.

    Previously, Active Record would inefficiently connect twice to each database, now it only
    connects once per database to reverify the schema.

    *Iliana Hadzhiatanasova*

*   Add `unique_by` option to `insert_all!`.

    *Chedli Bourguiba*

*   Fix PostgreSQL schema dumping to handle schema-qualified table names in foreign_key references that span different schemas.

        # before
        add_foreign_key "hst.event_log_attributes", "hst.event_logs" # emits correctly because they're in the same schema (hst)
        add_foreign_key "hst.event_log_attributes", "hst.usr.user_profiles", column: "created_by_id" # emits hst.user.* when user.* is expected

        # after
        add_foreign_key "hst.event_log_attributes", "hst.event_logs"
        add_foreign_key "hst.event_log_attributes", "usr.user_profiles", column: "created_by_id"

    *Chiperific*

*   Add `PostgreSQLAdapter.register_type_mapping` for custom SQL type registration.

    Third-party gems can now register custom type mappings without prepending
    internal methods:

        ActiveRecord::ConnectionAdapters::PostgreSQLAdapter.register_type_mapping do |type_map|
          type_map.register_type("geometry") do |oid, fmod, sql_type|
            MyGeometryType.new(sql_type)
          end
        end

    Callbacks execute in registration order.

    *Abdelkader Boudih*

*   Yield the transaction object to the block when using `with_lock`.

    *Ngan Pham*

*   Fix bug when `current_transaction.isolation` would not have been reset in test env.

    Additionally, extending the change in [#55549](https://github.com/rails/rails/pull/55549)
    to handle `requires_new: true`.

    *Kir Shatrov*

*   Allow `schema_dump` configuration to be an absolute path.

    Previously, the `schema_dump` configuration was always joined with the
    `db_dir` path. Now, if an absolute path is provided, it will be used as-is.

    *Mike Dalessio*

*   Decode PostgreSQL bytea and money columns when they appear in direct
    query results.

    bytea columns are now decoded to binary-encoded Strings, and money columns
    are decoded to BigDecimal instead of String.

    ```ruby
    ActiveRecord::Base.connection
         .select_value("select '\\x48656c6c6f'::bytea").encoding #=> Encoding::BINARY

    ActiveRecord::Base.connection
         .select_value("select '12.34'::money").class #=> BigDecimal
    ```

    *Matthew Draper*

*   Add support for configuring migration strategy on a per-adapter basis.

    `migration_strategy` can now be set on individual adapter classes, overriding
    the global `ActiveRecord.migration_strategy`. This allows individual databases to
    customize migration execution logic:

    ```ruby
    class CustomPostgresStrategy < ActiveRecord::Migration::DefaultStrategy
      def drop_table(*)
        # Custom logic specific to PostgreSQL
      end
    end

    ActiveRecord::ConnectionAdapters::PostgreSQLAdapter.migration_strategy = CustomPostgresStrategy
    ```

    *Adrianna Chang*

*   Allow either explain format syntax for EXPLAIN queries.

    MySQL uses FORMAT=JSON whereas Postgres uses FORMAT JSON. We should be
    able to accept both formats as options.

    *Gannon McGibbon*

*   On MySQL parallel test database table reset to use `DELETE` instead of `TRUNCATE`.

    Truncating on MySQL is very slow even on empty or nearly empty tables.

    As a result of this change auto increment counters are now no longer reset between test
    runs on MySQL and the `SKIP_TEST_DATABASE_TRUNCATE` environment variable no longer has
    any effect.

    *Donal McBreen*

*   Fix inconsistency in PostgreSQL handling of unbounded time range types

    Use `-infinity` rather than `NULL` for the lower value of PostgreSQL time
    ranges when saving records with a Ruby range that begins with `nil`.

    ```ruby
    create_table :products do |t|
      t.tsrange :period
    end
    class Product < ActiveRecord::Base; end

    t = Time.utc(2000)

    Product.create(period: t...nil)
    Product.create(period: nil...t)
    ```

    Previously this would create two records using different values to represent
    lower-unbounded and upper-unbounded ranges.

    ```
    ["2000-01-01 00:00:00",infinity)
    (NULL,"2000-01-01 00:00:00")
    ```

    Now both will use `-infinity`/`infinity` which are handled differently than
    `NULL` by some PostgreSQL range operators (e.g., `lower_inf`) and support
    both exclusive and inclusive bounds.

    ```
    ["2000-01-01 00:00:00",infinity)
    [-infinity,"2000-01-01 00:00:00")
    ```

    *Martin-Alexander*

*   Database-specific shard swap prohibition

    In #43485 (v7.0.0), shard swapping prohibition was introduced as a global
    switch that applied to all databases.

    For the use case of a multi-database application, the global prohibition is
    overly broad, and so with this change the method `prohibit_shard_swapping`
    will scope the prohibition to the same connection class (i.e.,
    `connection_specification_name`). This allows an application to prohibit
    shard swapping on a specific database while allowing it on all others.

    *Mike Dalessio*

*   Fix upsert_all when using repeated timestamp attributes.

    *Gannon McGibbon*

*   PostgreSQL enable drop database FORCE option.

    One of the benefits of developing with MySQL is that it allows dropping the
    current database without first disconnecting clients. As a result developers
    can use `bin/rails db:reset` and similar, without first shutting down
    instances of the app, Rails consoles, background workers, etc. By default
    PostgreSQL fails to drop a database when clients are connected and displays
    the following error:

      > PG::ObjectInUse: ERROR:  database "xyz" is being accessed by other users (PG::ObjectInUse)

    This is frustrating when working in development where the database may be
    dropped frequently.

    PostgreSQL 13 added the `FORCE` option to the `DROP DATABASE` statement
    ([PostgreSQL docs](https://www.postgresql.org/docs/current/sql-dropdatabase.html))
    which automatically disconnects clients before dropping the database.
    This option is automatically enabled for supported PostgreSQL versions.

    *Steven Webb*

*   Raise specific exception when a prohibited shard change is attempted.

    The new `ShardSwapProhibitedError` exception allows applications and
    connection-related libraries to more easily recover from this specific
    scenario. Previously an `ArgumentError` was raised, so the new exception
    subclasses `ArgumentError` for backwards compatibility.

    *Mike Dalessio*

*   Fix SQLite3 data loss during table alterations with CASCADE foreign keys.

    When altering a table in SQLite3 that is referenced by child tables with
    `ON DELETE CASCADE` foreign keys, ActiveRecord would silently delete all
    data from the child tables. This occurred because SQLite requires table
    recreation for schema changes, and during this process the original table
    is temporarily dropped, triggering CASCADE deletes on child tables.

    The root cause was incorrect ordering of operations. The original code
    wrapped `disable_referential_integrity` inside a transaction, but
    `PRAGMA foreign_keys` cannot be modified inside a transaction in SQLite -
    attempting to do so simply has no effect. This meant foreign keys remained
    enabled during table recreation, causing CASCADE deletes to fire.

    The fix reverses the order to follow the official SQLite 12-step ALTER TABLE
    procedure: `disable_referential_integrity` now wraps the transaction instead
    of being wrapped by it. This ensures foreign keys are properly disabled
    before the transaction starts and re-enabled after it commits, preventing
    CASCADE deletes while maintaining data integrity through atomic transactions.

    *Ruy Rocha*

*   Fix negative scopes for enums to include records with `nil` values.

    *fatkodima*

*   Improve support for SQLite database URIs.

    The `db:create` and `db:drop` tasks now correctly handle SQLite database URIs, and the
    SQLite3Adapter will create the parent directory if it does not exist.

    *Mike Dalessio*

Please check [8-1-stable](https://github.com/rails/rails/blob/8-1-stable/activerecord/CHANGELOG.md) for previous changes.
