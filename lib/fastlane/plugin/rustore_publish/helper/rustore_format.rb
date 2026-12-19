module Fastlane
  module RustorePublish
    # One-line descriptions of RuStore API objects for the log.
    module RustoreFormat
      # @param package [Hash] an item of `packages` from the v2 version details
      def self.package(package)
        size = package["size"] ? "#{(package['size'].to_i / 1_048_576.0).round(1)} MB" : "size unknown"
        kind = package["isMainApk"] ? "main" : "secondary"
        kind += ", HMS" if package["servicesType"] == "HMS"
        "#{package['fileName']} — versionCode=#{package['verCode']}, #{size}, #{kind}"
      end
    end
  end
end
