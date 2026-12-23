# frozen_string_literal: true

require_relative "../../test_helper"

class ActionMailbox::InboundEmail::MessageIdTest < ActiveSupport::TestCase
  test "message id is extracted from raw email" do
    inbound_email = create_inbound_email_from_fixture("welcome.eml")
    assert_equal "0CB459E0-0336-41DA-BC88-E6E28C697DDB@37signals.com", inbound_email.message_id
  end

  test "message id is generated if its missing" do
    inbound_email = create_inbound_email_from_source "Date: Fri, 28 Sep 2018 11:08:55 -0700\r\nTo: a@example.com\r\nMime-Version: 1.0\r\nContent-Type: text/plain\r\nContent-Transfer-Encoding: 7bit\r\n\r\nHello!"
    assert_not_nil inbound_email.message_id
  end

  test "message id is only read from the header" do
    [ "\n", "\r\n", "\r" ].each do |line_end|
      source = [ "", "From: a@example.com", "Message-ID: <id@example.com>", "", "Message-ID: <body@example.com>", "" ].join(line_end)
      assert_equal "id@example.com", create_inbound_email_from_source(source).message_id
    end

    source = "From: a@example.com\n\nMessage-ID: <body@example.com>\n"
    assert_not_equal "body@example.com", create_inbound_email_from_source(source).message_id
  end

  test "message id is extracted from an email without a body" do
    assert_equal "id@example.com", create_inbound_email_from_source("Message-ID: <id@example.com>").message_id
  end
end
