# frozen_string_literal: true

require "test_helper"
require "database/setup"
require "minitest/mock"

class ActiveStorage::Representations::ProxyControllerWithVariantsTest < ActionDispatch::IntegrationTest
  setup do
    @blob = create_file_blob filename: "racecar.jpg"
    @transformations = { resize_to_limit: [100, 100] }
  end

  test "showing variant attachment" do
    get rails_blob_representation_proxy_url(
      disposition: :attachment,
      filename: @blob.filename,
      signed_blob_id: @blob.signed_id,
      variation_key: ActiveStorage::Variation.encode(@transformations))

    assert_response :ok
    assert_match(/^attachment/, response.headers["Content-Disposition"])
    assert_equal @blob.variant(@transformations).download, response.body
  end

  test "showing variant attachment with filename" do
    get rails_blob_representation_proxy_url(
      disposition: { disposition: :attachment, filename: "file.jpg" },
      filename: @blob.filename,
      signed_blob_id: @blob.signed_id,
      variation_key: ActiveStorage::Variation.encode(@transformations))

    assert_response :ok
    assert_match(/^attachment; filename="file\.jpg";/, response.headers["Content-Disposition"])
    assert_equal @blob.variant(@transformations).download, response.body
  end

  test "showing variant attachment with filename keeps the variant's extension" do
    get rails_blob_representation_proxy_url(
      disposition: { disposition: :attachment, filename: "evil.hta" },
      filename: @blob.filename,
      signed_blob_id: @blob.signed_id,
      variation_key: ActiveStorage::Variation.encode(@transformations))

    assert_response :ok
    assert_match(/^attachment; filename="evil\.jpg";/, response.headers["Content-Disposition"])
  end

  test "showing variant inline" do
    get rails_blob_representation_proxy_url(
      filename: @blob.filename,
      signed_blob_id: @blob.signed_id,
      variation_key: ActiveStorage::Variation.encode(@transformations))

    assert_response :ok
    assert_match(/^inline/, response.headers["Content-Disposition"])
    assert_equal @blob.variant(@transformations).download, response.body
  end

  test "showing variant with an arbitrary disposition" do
    get rails_blob_representation_proxy_url(
      disposition: 'attachment; filename="invoice.exe"',
      filename: @blob.filename,
      signed_blob_id: @blob.signed_id,
      variation_key: ActiveStorage::Variation.encode(@transformations))

    assert_response :ok
    assert_match(/^inline; /, response.headers["Content-Disposition"])
    assert_no_match(/invoice\.exe/, response.headers["Content-Disposition"])
  end

  test "showing variant with an arbitrary disposition nested within disposition" do
    get rails_blob_representation_proxy_url(
      disposition: { disposition: "attachment; filename*=UTF-8''evil.hta" },
      filename: @blob.filename,
      signed_blob_id: @blob.signed_id,
      variation_key: ActiveStorage::Variation.encode(@transformations))

    assert_response :ok
    assert_match(/^inline; /, response.headers["Content-Disposition"])
    assert_no_match(/evil\.hta/, response.headers["Content-Disposition"])
  end

  test "showing untracked variant" do
    without_variant_tracking do
      get rails_blob_representation_proxy_url(
        disposition: :attachment,
        filename: @blob.filename,
        signed_blob_id: @blob.signed_id,
        variation_key: ActiveStorage::Variation.encode(@transformations))

      assert_response :ok
      assert_match(/^attachment/, response.headers["Content-Disposition"])
      assert_equal @blob.variant(@transformations).download, response.body
    end
  end

  test "showing variant with invalid signed blob ID" do
    get rails_blob_representation_proxy_url(
      filename: @blob.filename,
      signed_blob_id: "invalid",
      variation_key: ActiveStorage::Variation.encode(@transformations))

    assert_response :not_found
  end

  test "showing variant with invalid variation key" do
    get rails_blob_representation_proxy_url(
      filename: @blob.filename,
      signed_blob_id: @blob.signed_id,
      variation_key: "invalid")

    assert_response :not_found
  end

  test "showing variant of a blob whose file is missing" do
    @blob.service.delete(@blob.key)

    get rails_blob_representation_proxy_url(
      filename: @blob.filename,
      signed_blob_id: @blob.signed_id,
      variation_key: ActiveStorage::Variation.encode(@transformations))

    assert_response :not_found
    assert_equal "no-store", response.headers["Cache-Control"]
  end

  test "sessions are disabled" do
    get rails_blob_representation_proxy_url(
      disposition: :attachment,
      filename: @blob.filename,
      signed_blob_id: @blob.signed_id,
      variation_key: ActiveStorage::Variation.encode(@transformations))
    assert request.session_options[:skip],
      "Expected request.session_options[:skip] to be true"
  end
end

class ActiveStorage::Representations::ProxyControllerWithVariantsWithStrictLoadingTest < ActionDispatch::IntegrationTest
  setup do
    @blob = create_file_blob filename: "racecar.jpg"
    @transformations = { resize_to_limit: [100, 100] }
    @blob.variant(@transformations).processed
  end

  test "showing existing variant record"  do
    with_strict_loading_by_default do
      get rails_blob_representation_proxy_url(
        filename: @blob.filename,
        signed_blob_id: @blob.signed_id,
        variation_key: ActiveStorage::Variation.encode(@transformations))
    end

    assert_response :ok
    assert_match(/^inline/, response.headers["Content-Disposition"])
    assert_equal @blob.variant(@transformations).download, response.body
  end


  test "returns a 404 with no-store if the file is not found on download" do
    # This mock requires a pre-processed variant as processing the variant will call to download
    mock_download = lambda do |_|
      raise ActiveStorage::FileNotFoundError.new "File still uploading!"
    end

    @blob.service.stub(:download, mock_download) do
      get rails_blob_representation_proxy_url(
        filename: @blob.filename,
        signed_blob_id: @blob.signed_id,
        variation_key: ActiveStorage::Variation.encode(@transformations))
    end
    assert_response :not_found
    assert_equal "no-store", response.headers["Cache-Control"]
  end

  test "returns a 500 with no-store if an error is raised on download" do
    # This mock requires a pre-processed variant as processing the variant will call to download
    mock_download = lambda do |_|
      raise StandardError.new "Something is not cool!"
    end

    @blob.service.stub(:download, mock_download) do
      get rails_blob_representation_proxy_url(
        filename: @blob.filename,
        signed_blob_id: @blob.signed_id,
        variation_key: ActiveStorage::Variation.encode(@transformations))
    end
    assert_response :internal_server_error
    assert_equal "no-store", response.headers["Cache-Control"]
  end
end

class ActiveStorage::Representations::ProxyControllerWithPreviewsTest < ActionDispatch::IntegrationTest
  setup do
    @blob = create_file_blob filename: "report.pdf", content_type: "application/pdf"
    @transformations = { resize_to_limit: [100, 100] }
  end

  test "showing preview inline" do
    get rails_blob_representation_proxy_url(
      filename: @blob.filename,
      signed_blob_id: @blob.signed_id,
      variation_key: ActiveStorage::Variation.encode(@transformations))

    assert_response :ok
    assert_match(/^inline/, response.headers["Content-Disposition"])
    assert_equal @blob.preview(@transformations).download, response.body
  end

  test "showing preview with invalid signed blob ID" do
    get rails_blob_representation_proxy_url(
      filename: @blob.filename,
      signed_blob_id: "invalid",
      variation_key: ActiveStorage::Variation.encode(@transformations))

    assert_response :not_found
  end

  test "showing preview with invalid variation key" do
    get rails_blob_representation_proxy_url(
      filename: @blob.filename,
      signed_blob_id: @blob.signed_id,
      variation_key: "invalid")

    assert_response :not_found
  end

  test "showing preview of a blob whose file is missing" do
    @blob.service.delete(@blob.key)

    get rails_blob_representation_proxy_url(
      filename: @blob.filename,
      signed_blob_id: @blob.signed_id,
      variation_key: ActiveStorage::Variation.encode(@transformations))

    assert_response :not_found
    assert_equal "no-store", response.headers["Cache-Control"]
  end
end

class ActiveStorage::Representations::ProxyControllerWithPreviewsWithStrictLoadingTest < ActionDispatch::IntegrationTest
  setup do
    @blob = create_file_blob filename: "report.pdf", content_type: "application/pdf"
    @transformations = { resize_to_limit: [100, 100] }
    @blob.preview(@transformations).processed
  end

  test "showing existing preview record" do
    with_strict_loading_by_default do
      get rails_blob_representation_proxy_url(
        filename: @blob.filename,
        signed_blob_id: @blob.signed_id,
        variation_key: ActiveStorage::Variation.encode(@transformations))
    end

    assert_response :ok
    assert_match(/^inline/, response.headers["Content-Disposition"])
    assert_equal @blob.preview(@transformations).download, response.body
  end
end
