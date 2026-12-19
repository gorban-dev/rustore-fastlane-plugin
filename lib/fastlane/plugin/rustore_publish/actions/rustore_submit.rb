require "fastlane/action"
require_relative "../helper/rustore_auth"
require_relative "../helper/rustore_client"
require_relative "../helper/rustore_format"
require_relative "../helper/rustore_logger"
require_relative "../helper/rustore_options"

module Fastlane
  module Actions
    # Sends an existing draft for moderation.
    #
    # RuStore Console does not show files uploaded through the API until the
    # draft is submitted, so a draft left by rustore_upload(submit_for_review:
    # false) cannot be submitted with the Console button: this action does it.
    # It only submits; it never creates, deletes or uploads.
    class RustoreSubmitAction < Action
      TOTAL_STEPS = 3

      def self.run(params)
        private_key  = RustorePublish::RustoreOptions.private_key!(params)
        package_name = params[:package_name]
        logger       = RustorePublish::RustoreLogger.new(total_steps: TOTAL_STEPS)

        # ── Step 1: Authentication ─────────────────────────────────────────────
        logger.step(1, "Authentication")
        auth = RustorePublish::RustoreAuth.new(
          key_id:      params[:key_id],
          private_key: private_key,
          logger:      logger
        )
        auth.refresh!
        logger.success("JWE token obtained")

        client = RustorePublish::RustoreClient.new(auth: auth, logger: logger)

        # ── Step 2: Draft ──────────────────────────────────────────────────────
        logger.step(2, "Draft")
        version_id = params[:version_id]
        listed     = nil
        if version_id.nil?
          listed = client.find_existing_draft(package_name: package_name)
          if listed.nil?
            logger.error(
              "#{package_name} has no draft to submit",
              hint: "Upload the builds with rustore_upload(submit_for_review: false) first, or pass version_id"
            )
          end
          version_id = (listed["versionId"] || listed["publishId"]).to_i
        end

        details = client.version_details(package_name: package_name, version_id: version_id, tolerant: true) || {}
        status  = details["versionStatus"]
        if status && status != "DRAFT"
          logger.error(
            "Version #{version_id} is not a draft (status: #{status})",
            hint: "Only a draft can be sent for moderation; this version has already left the draft state"
          )
        end

        packages = details["packages"]
        logger.table(draft_rows(package_name, version_id, details, listed, params[:update_priority]))

        if packages.is_a?(Array) && packages.empty?
          logger.error(
            "Draft #{version_id} has no APK or AAB",
            hint: "Upload the builds with rustore_upload(submit_for_review: false) and submit the draft it creates"
          )
        end
        unless packages.is_a?(Array)
          logger.warning("RuStore did not return the file list of draft #{version_id} — submitting it, RuStore checks the files itself")
        end

        # ── Step 3: Submit for moderation ─────────────────────────────────────
        logger.step(3, "Submitting for moderation")
        client.submit_for_review(package_name: package_name, version_id: version_id, update_priority: params[:update_priority])
        logger.success("Submitted for moderation")

        logger.finalize
        UI.success("#{RustorePublish::RustoreLogger::PREFIX} All done! #{package_name} versionId=#{version_id} submitted to RuStore.")
        version_id
      end

      def self.draft_rows(package_name, version_id, details, listed, update_priority)
        rollout = [details["partialValue"], listed && listed["partialValue"]].find { |v| v.to_i > 0 }
        rows = [
          ["Package",         package_name],
          ["Version ID",      version_id],
          ["Version name",    details["versionName"] || (listed && listed["versionName"]) || "(not set)"],
          ["Publish type",    details["publishType"] || (listed && listed["publishType"]) || "(unknown)"],
          ["Rollout",         rollout ? "#{rollout}%" : "(unknown)"],
          ["Update priority", update_priority]
        ]
        Array(details["packages"]).each { |package| rows << ["File", RustorePublish::RustoreFormat.package(package)] }
        rows
      end

      # ── Parameter definitions ────────────────────────────────────────────────

      def self.available_options
        RustorePublish::RustoreOptions.credentials + [
          FastlaneCore::ConfigItem.new(
            key:         :version_id,
            env_name:    "RUSTORE_VERSION_ID",
            description: "versionId of the draft to submit, as printed by rustore_upload; omit to submit the current draft",
            type:        Integer,
            optional:    true
          ),
          FastlaneCore::ConfigItem.new(
            key:           :update_priority,
            env_name:      "RUSTORE_UPDATE_PRIORITY",
            description:   "In-app update priority sent with the moderation request: 0 (min) to 5 (max)",
            default_value: 0,
            type:          Integer,
            optional:      true,
            verify_block:  proc { |v| UI.user_error!("update_priority must be between 0 and 5") unless (0..5).cover?(v) }
          )
        ]
      end

      def self.description
        "Send an existing RuStore draft for moderation"
      end

      def self.details
        <<~DETAILS
          Sends a draft for moderation through the RuStore Public API. Use it after
          rustore_upload(submit_for_review: false), once the draft is ready.

          RuStore Console shows a draft created through the API at once, but not
          the files uploaded through the API: they appear only after the draft is
          submitted. The Console button therefore cannot submit such a draft.

          Before the request the action prints the draft and the files RuStore
          holds for it, and stops if the draft has no files or the version is no
          longer a draft. It does not create, delete or upload anything.
        DETAILS
      end

      def self.return_value
        "versionId of the submitted version"
      end

      def self.authors
        ["Sergey Gorban"]
      end

      def self.example_code
        [
          'rustore_submit(
            package_name: "com.example.app",
            key_id:       ENV["RUSTORE_KEY_ID"],
            private_key:  ENV["RUSTORE_PRIVATE_KEY"]
          )',
          'rustore_submit(
            package_name:    "com.example.app",
            key_id:          ENV["RUSTORE_KEY_ID"],
            private_key:     ENV["RUSTORE_PRIVATE_KEY"],
            version_id:      2065020619,
            update_priority: 3
          )'
        ]
      end

      def self.category
        :production
      end

      def self.is_supported?(platform)
        platform == :android
      end
    end
  end
end
