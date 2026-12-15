#!/usr/bin/env ruby
require "yaml"

root = File.expand_path("..", __dir__)
workflow = YAML.safe_load(File.read(File.join(root, ".github/workflows/release.yml")))
release_job = workflow.fetch("jobs").fetch("release")
release_steps = release_job.fetch("steps")
checkout = release_steps.first
abort "Release checkout must resolve a tag, not a branch" unless checkout.dig("with", "ref") == 'refs/tags/${{ inputs.tag || github.ref_name }}'
abort "Release jobs must retain queued runs" unless workflow.dig("concurrency", "queue") == "max"

arm64_verify = release_steps.find { |step| step["name"] == "Verify arm64 archive and checksum" }.fetch("run")
universal_verify = release_steps.find { |step| step["name"] == "Verify release archive and checksum" }.fetch("run")
[arm64_verify, universal_verify].each do |script|
  abort "Release verification must run --smoke-test on the extracted app" unless script.include?("--smoke-test")
  abort "Release verification must check Metadata.appintents" unless script.include?("Metadata.appintents/extract.actionsdata")
  abort "Release verification must check OpenAwayWidget.appex" unless script.include?("OpenAwayWidget.appex")
  abort "Release verification must check LC_BUILD_VERSION SDK" unless script.include?("LC_BUILD_VERSION")
end

dmg_steps = workflow.fetch("jobs").fetch("create-dmg").fetch("steps")
download = dmg_steps.find { |step| step["name"] == "Verify and download published app" }.fetch("run")
abort "DMG job must refuse to overwrite existing DMG assets" unless download.include?("OpenAway-macos-universal.dmg") && download.include?("OpenAway-macos.dmg")

packaging = dmg_steps.find { |step| step["name"] == "Package and verify DMG" }.fetch("run")
abort "DMG packaging must not add FinderInfo to the signed app" if packaging.include?("--hide-extension")
abort "DMG packaging must include the Applications shortcut" unless packaging.include?("--app-drop-link ")
abort "DMG packaging must verify the mounted app's signature" unless packaging.include?('codesign --verify --deep --strict "$WORK_DIR/mount/OpenAway.app"')
abort "DMG packaging must verify mounted arm64 and x86_64 slices" unless packaging.include?('-verify_arch arm64') && packaging.include?('-verify_arch x86_64')
abort "DMG packaging must verify the mounted app matches source" unless packaging.include?('diff -qr source/OpenAway.app "$WORK_DIR/mount/OpenAway.app"')
abort "DMG packaging must verify the Applications shortcut" unless packaging.include?('[[ -L "$WORK_DIR/mount/Applications" && "$(readlink "$WORK_DIR/mount/Applications")" == /Applications ]]')

puts "PASS: release tag, queue, verification, and signed DMG guards."
