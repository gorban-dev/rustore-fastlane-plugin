require "spec_helper"

RSpec.describe Fastlane::Actions::RustoreSubmitAction do
  let(:rsa_pem)    { test_private_key_pem }
  let(:draft_id)   { 77 }
  let(:drafts_url) { "#{RUSTORE_API_BASE}/application/#{TEST_PACKAGE}/version?versionStatuses=DRAFT" }
  let(:commit_re)  { %r{/version/\d+/commit} }

  let(:draft_details) do
    {
      "versionId" => draft_id, "versionStatus" => "DRAFT", "versionName" => "3.0.0",
      "publishType" => "INSTANTLY", "partialValue" => 25,
      "packages" => [
        { "fileName" => "app-rustoreGms.aab", "verCode" => 300, "verName" => "3.0.0",
          "size" => 40_370_176, "isMainApk" => true, "servicesType" => "Unknown" },
        { "fileName" => "app-rustoreHms.apk", "verCode" => 300, "verName" => "3.0.0",
          "size" => 62_390_272, "isMainApk" => false, "servicesType" => "HMS" }
      ]
    }
  end

  def details_url(id)
    "https://public-api-m.rustore.ru/public/v2/application/#{TEST_PACKAGE}/version/#{id}"
  end

  def commit_url(id, priority: 0)
    "#{RUSTORE_API_BASE}/application/#{TEST_PACKAGE}/version/#{id}/commit?priorityUpdate=#{priority}"
  end

  def json(status, body)
    { status: status, body: JSON.generate(body), headers: { "Content-Type" => "application/json" } }
  end

  def stub_drafts(content)
    stub_request(:get, drafts_url).to_return(json(200, { code: "OK", body: { content: content } }))
  end

  def stub_details(id, body)
    stub_request(:get, details_url(id)).to_return(json(200, { code: "OK", body: body }))
  end

  def stub_commit(id, priority: 0)
    stub_request(:post, commit_url(id, priority: priority)).to_return(json(200, { code: "OK", body: nil }))
  end

  def run_submit(extra = "", private_key: rsa_pem)
    Fastlane::FastFile.new.parse(<<~LANE).runner.execute(:test)
      lane :test do
        rustore_submit(
          package_name: '#{TEST_PACKAGE}',
          key_id:       'test-key',
          private_key:  #{private_key.inspect}#{extra}
        )
      end
    LANE
  end

  # The action only submits: it never creates, deletes or uploads.
  after do
    expect(WebMock).not_to have_requested(:delete, /rustore\.ru/)
    expect(WebMock).not_to have_requested(:post, %r{/version(\?|$)})
    expect(WebMock).not_to have_requested(:post, %r{/(aab|apk)(\?|$)})
  end

  context "without version_id, when a draft with files exists" do
    before do
      stub_auth_success
      stub_drafts([{ "versionId" => draft_id, "versionStatus" => "DRAFT" }])
      stub_details(draft_id, draft_details)
      stub_commit(draft_id)
    end

    it "submits the draft it found and returns its id" do
      expect(run_submit).to eq(draft_id)
      expect(WebMock).to have_requested(:post, commit_url(draft_id)).once
    end

    it "shows the draft and its files before submitting" do
      run_submit

      expect(FastlaneCore::UI).to have_received(:message).with(/Version ID\s+: 77/)
      expect(FastlaneCore::UI).to have_received(:message).with(/Version name\s+: 3\.0\.0/)
      expect(FastlaneCore::UI).to have_received(:message).with(/Publish type\s+: INSTANTLY/)
      expect(FastlaneCore::UI).to have_received(:message).with(/Rollout\s+: 25%/)
      expect(FastlaneCore::UI).to have_received(:message).with(/app-rustoreGms\.aab.*versionCode=300.*38\.5 MB.*main/)
      expect(FastlaneCore::UI).to have_received(:message).with(/app-rustoreHms\.apk.*versionCode=300.*59\.5 MB.*HMS/)
    end
  end

  context "without version_id, when there is no draft" do
    before do
      stub_auth_success
      stub_drafts([])
    end

    it "fails and does not submit anything" do
      expect { run_submit }.to raise_error(FastlaneCore::Interface::FastlaneError, /no draft/i)
      expect(WebMock).not_to have_requested(:post, commit_re)
    end
  end

  context "when the draft has no files" do
    before do
      stub_auth_success
      stub_drafts([{ "versionId" => draft_id, "versionStatus" => "DRAFT" }])
      stub_details(draft_id, draft_details.merge("packages" => [], "versionName" => nil))
    end

    it "fails before the moderation request" do
      expect { run_submit }.to raise_error(FastlaneCore::Interface::FastlaneError, /77.*no APK or AAB/)
      expect(WebMock).not_to have_requested(:post, commit_re)
    end
  end

  context "with version_id" do
    before do
      stub_auth_success
      stub_details(555, draft_details.merge("versionId" => 555))
    end

    it "submits that version without looking for a draft" do
      stub_commit(555)

      expect(run_submit(", version_id: 555")).to eq(555)
      expect(WebMock).to have_requested(:post, commit_url(555)).once
      expect(WebMock).not_to have_requested(:get, drafts_url)
    end

    it "passes update_priority to the moderation request" do
      stub_commit(555, priority: 3)

      run_submit(", version_id: 555, update_priority: 3")
      expect(WebMock).to have_requested(:post, commit_url(555, priority: 3)).once
    end
  end

  context "when the version is no longer a draft" do
    before do
      stub_auth_success
      stub_details(555, draft_details.merge("versionId" => 555, "versionStatus" => "MODERATION"))
    end

    it "fails with the status and does not submit" do
      expect { run_submit(", version_id: 555") }
        .to raise_error(FastlaneCore::Interface::FastlaneError, /555.*not a draft.*MODERATION/)
      expect(WebMock).not_to have_requested(:post, commit_re)
    end
  end

  # The v2 details answer is taken from the documentation, not from a live
  # account: when it is unavailable, RuStore itself decides on the commit.
  context "when RuStore does not return the version details" do
    before do
      stub_auth_success
      stub_drafts([{ "versionId" => draft_id, "versionStatus" => "DRAFT" }])
      stub_request(:get, details_url(draft_id)).to_return(json(404, { code: "ERROR", message: "Not found" }))
      stub_commit(draft_id)
    end

    it "warns and still submits" do
      expect(run_submit).to eq(draft_id)
      expect(FastlaneCore::UI).to have_received(:important).with(/file list/)
      expect(WebMock).to have_requested(:post, commit_url(draft_id)).once
    end
  end

  context "when RuStore rejects the moderation request" do
    before do
      stub_auth_success
      stub_drafts([{ "versionId" => draft_id, "versionStatus" => "DRAFT" }])
      stub_details(draft_id, draft_details)
      stub_request(:post, commit_url(draft_id))
        .to_return(json(400, { code: "ERROR", message: "Version must have at least one main non-HMS apk-file" }))
    end

    it "fails with the RuStore message and a hint" do
      expect { run_submit }.to raise_error(FastlaneCore::Interface::FastlaneError, /main non-HMS/)
      expect(FastlaneCore::UI).to have_received(:error).with(/AAB or a main APK/)
    end
  end

  context "when the key is empty" do
    it "fails before any request" do
      expect { run_submit(private_key: "") }
        .to raise_error(FastlaneCore::Interface::FastlaneError, /private_key или private_key_path не задан/)
      expect(WebMock).not_to have_requested(:any, /rustore\.ru/)
    end
  end

  it "rejects update_priority outside 0..5" do
    expect { run_submit(", version_id: 555, update_priority: 6") }
      .to raise_error(FastlaneCore::Interface::FastlaneError, /update_priority must be between 0 and 5/)
  end
end