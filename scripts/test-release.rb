#!/usr/bin/env ruby
require "open3"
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
  abort "Release verification must check WinkWidget.appex" unless script.include?("WinkWidget.appex")
  abort "Release verification must check LC_BUILD_VERSION SDK" unless script.include?("LC_BUILD_VERSION")
end

dmg_steps = workflow.fetch("jobs").fetch("create-dmg").fetch("steps")
download = dmg_steps.find { |step| step["name"] == "Verify and download published app" }.fetch("run")
selection, rest = download.split(/^WORK_DIR=\$\(mktemp -d\)\n/, 2)
abort "DMG job must select assets before creating a temporary directory" unless selection && rest

def run_selection(selection, assets)
  script = <<~SH
    gh() {
      [[ "$1" == "release" && "$2" == "view" ]] || return 99
      printf '%s' "$STUB_ASSETS"
    }
    #{selection}
    printf '%s|%s|%s|%s\\n' "$UNIVERSAL_ZIP" "$APP_NAME" "$APP_BUNDLE" "$DMG_NAME"
  SH
  Open3.capture3({ "RELEASE_TAG" => "v1.2.3", "STUB_ASSETS" => assets.join("\n") }, "bash", "-c", script)
end

[
  [["Wink-macos-universal.zip", "Wink-macos-arm64.zip"], "Wink-macos-universal.zip|Wink|Wink.app|Wink-macos-universal.dmg"],
  [["Wink-macos.zip"], "Wink-macos.zip|Wink|Wink.app|Wink-macos-universal.dmg"],
  [["OpenAway-macos-universal.zip", "OpenAway-macos-arm64.zip"], "OpenAway-macos-universal.zip|OpenAway|OpenAway.app|OpenAway-macos-universal.dmg"],
  [["OpenAway-macos.zip"], "OpenAway-macos.zip|OpenAway|OpenAway.app|OpenAway-macos-universal.dmg"],
  [["Wink-macos.zip", "Wink-macos-universal.zip"], "Wink-macos-universal.zip|Wink|Wink.app|Wink-macos-universal.dmg"],
  [["OpenAway-macos.zip", "OpenAway-macos-universal.zip"], "OpenAway-macos-universal.zip|OpenAway|OpenAway.app|OpenAway-macos-universal.dmg"],
  [["OpenAway-macos-universal.zip", "Wink-macos.zip"], "Wink-macos.zip|Wink|Wink.app|Wink-macos-universal.dmg"],
].each do |assets, expected|
  out, err, status = run_selection(selection, assets)
  abort "DMG selection failed for #{assets.inspect}: #{out}#{err}" unless status.success? && out.strip == expected
end

[
  [],
  ["Wink-macos-arm64.zip", "Wink-macos-arm64.zip.sha256"],
  ["OpenAway-macos-arm64.zip", "OpenAway-macos-arm64.zip.sha256"],
  ["Other-macos-universal.zip"],
  ["Wink-macos-universal.zip", "Wink-macos-universal.dmg"],
  ["Wink-macos-universal.zip", "Wink-macos-universal.dmg.sha256"],
  ["Wink-macos-universal.zip", "Wink-macos.dmg"],
  ["Wink-macos-universal.zip", "Wink-macos.dmg.sha256"],
  ["OpenAway-macos.zip", "OpenAway-macos-universal.dmg"],
  ["OpenAway-macos.zip", "OpenAway-macos-universal.dmg.sha256"],
  ["OpenAway-macos.zip", "OpenAway-macos.dmg"],
  ["OpenAway-macos.zip", "OpenAway-macos.dmg.sha256"],
].each do |assets|
  out, _err, status = run_selection(selection, assets)
  abort "DMG selection must reject #{assets.inspect}, got: #{out}" if status.success?
end

%w[DMG_WORK_DIR DMG_APP_NAME DMG_APP_BUNDLE DMG_NAME].each do |env_var|
  abort "DMG job must export #{env_var} via GITHUB_ENV" unless rest.include?("#{env_var}=")
end
abort "DMG job must verify ZIP checksum" unless rest.include?('shasum -a 256 -c "$UNIVERSAL_ZIP.sha256"')
abort "DMG job must verify extracted app version" unless rest.include?('"$APP_BUNDLE/Contents/Info.plist"')
abort "DMG job must verify extracted app signature" unless rest.include?('codesign --verify --deep --strict "$APP_BUNDLE"')

packaging = dmg_steps.find { |step| step["name"] == "Package and verify DMG" }.fetch("run")
abort "DMG packaging must not add FinderInfo to the signed app" if packaging.include?("--hide-extension")
abort "DMG packaging must include the Applications shortcut" unless packaging.include?("--app-drop-link ")
abort "DMG packaging must use exported app and DMG names" unless packaging.include?('--volname "$DMG_APP_NAME"') && packaging.include?('--icon "$DMG_APP_BUNDLE"') && packaging.include?('"$DMG_WORK_DIR/$DMG_NAME"')
abort "DMG packaging must verify the mounted app's signature" unless packaging.include?('codesign --verify --deep --strict "$DMG_WORK_DIR/mount/$DMG_APP_BUNDLE"')
abort "DMG packaging must verify mounted arm64 and x86_64 slices" unless packaging.include?('"$DMG_WORK_DIR/mount/$DMG_APP_BUNDLE/Contents/MacOS/$DMG_APP_NAME" -verify_arch arm64') && packaging.include?('"$DMG_WORK_DIR/mount/$DMG_APP_BUNDLE/Contents/MacOS/$DMG_APP_NAME" -verify_arch x86_64')
abort "DMG packaging must verify the mounted app matches source" unless packaging.include?('diff -qr "source/$DMG_APP_BUNDLE" "$DMG_WORK_DIR/mount/$DMG_APP_BUNDLE"')
abort "DMG packaging must verify the Applications shortcut" unless packaging.include?('[[ -L "$DMG_WORK_DIR/mount/Applications" && "$(readlink "$DMG_WORK_DIR/mount/Applications")" == /Applications ]]')
abort "DMG packaging must write and verify DMG checksum" unless packaging.include?('shasum -a 256 "$DMG_NAME" > "$DMG_NAME.sha256"') && packaging.include?('shasum -a 256 -c "$DMG_NAME.sha256"')

publish = dmg_steps.find { |step| step["name"] == "Publish DMG assets" }.fetch("run")
abort "DMG publish must upload derived DMG and checksum without clobbering" unless publish.include?('"$DMG_WORK_DIR/$DMG_NAME"') && publish.include?('"$DMG_WORK_DIR/$DMG_NAME.sha256"') && !publish.include?("--clobber")

cleanup = dmg_steps.find { |step| step["name"] == "Clean packaging files" }.fetch("run")
abort "DMG cleanup must check exported mounted app bundle" unless cleanup.include?('"$DMG_WORK_DIR/mount/$DMG_APP_BUNDLE"')

puts "PASS: release tag, queue, verification, and signed DMG guards."
