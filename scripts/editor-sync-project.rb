#!/usr/bin/env ruby
# Canonical engine stays in the root Swift package; never copy engine sources.
require 'pathname'
require 'digest'
require 'fileutils'
gem 'xcodeproj', '= 1.28.1'
require 'xcodeproj'

root = Pathname.new(__dir__).parent
ios = root.join('editor/ios')
project = Xcodeproj::Project.open(ios.join('Runner.xcodeproj'))
runner = project.targets.find { |target| target.name == 'Runner' }
tests = project.targets.find { |target| target.name == 'RunnerTests' }
abort 'Missing expected Flutter app or test target.' unless runner && tests

package_class = Xcodeproj::Project::Object::XCLocalSwiftPackageReference
package = project.root_object.package_references.find do |reference|
  reference.is_a?(package_class) && reference.relative_path == '../..'
end
unless package
  package = project.new(package_class)
  package.relative_path = '../..'
  project.root_object.package_references << package
end

disposable_photos = ENV['EDITOR_DISPOSABLE_PHOTOS'] == '1' && ENV['GITHUB_ACTIONS'] == 'true' &&
                    ENV['EDITOR_CI_HOST'] == 'github-hosted'
remote_qa = disposable_photos && ENV['EDITOR_REMOTE_QA'] == '1' &&
            ENV['GITHUB_REF'] == 'refs/heads/codex/metadata-editor-v2-remote-qa'
conditions = '$(inherited) EDITOR_DISPOSABLE_PHOTOS'
conditions += ' EDITOR_REMOTE_QA' if remote_qa
conditions += ' EDITOR_QA_PLACES' if remote_qa && ENV['QA_MODE'] == 'Places'
if remote_qa && ENV['QA_MODE'] == 'Presentation'
  conditions += ' EDITOR_QA_PRESENTATION'
  conditions += ' EDITOR_QA_PORTRAIT' if ENV['QA_HOST'] == 'macos-15'
end
[[runner, 'Runner'], [tests, 'RunnerTests']].each do |target, directory|
  group = project.main_group.groups.find { |entry| entry.path == directory }
  abort "Missing #{directory} source group." unless group
  Dir.glob(ios.join(directory, '**/*.swift').to_s).sort.each do |path|
    next if File.basename(path) == 'SimulatorProvider.swift'
    relative = Pathname.new(path).relative_path_from(ios.join(directory)).to_s
    reference = group.files.find { |entry| entry.path == relative } || group.new_file(relative)
    unless target.source_build_phase.files_references.include?(reference)
      target.source_build_phase.add_file_reference(reference)
    end
  end
  if directory == 'RunnerTests'
    # Only synthetic samples from this run. Keep all media outside the device bundle.
    checksums = []
    %w[jpeg.jpeg heic.heic png.png mov.mov mp4.mp4 portrait20.mp4 variable44.mp4 two-tracks.mp4 pq10.mov prores.mov audio-first.mp4 screen.png].each do |spec|
      name, ext = spec.split('.')
      sample = root.join('build/editor/evidence/readback', "#{name}-source.#{ext}")
      next unless sample.file?
      checksums << "#{Digest::SHA256.file(sample).hexdigest}  #{sample.basename}"
      # Xcode rewrites PNGs into CgBI even with compression disabled on
      # some SDKs. Bundle opaque, checksum-bound bytes in the test target.
      packaged = root.join('build/editor/test-resources', "#{sample.basename}.bin")
      FileUtils.mkdir_p(packaged.dirname)
      FileUtils.copy_file(sample.to_s, packaged.to_s)
      relative = packaged.relative_path_from(ios.join(directory)).to_s
      reference = group.files.find { |entry| entry.path == relative } || group.new_file(relative)
      unless target.resources_build_phase.files_references.include?(reference)
        target.resources_build_phase.add_file_reference(reference)
      end
    end
    unless checksums.empty?
      hashes = root.join('build/editor/evidence/fixture-checksums.txt')
      hashes.write(checksums.join("\n") + "\n")
      relative = hashes.relative_path_from(ios.join(directory)).to_s
      reference = group.files.find { |entry| entry.path == relative } || group.new_file(relative)
      unless target.resources_build_phase.files_references.include?(reference)
        target.resources_build_phase.add_file_reference(reference)
      end
    end
  end
  if directory == 'Runner'
    manifest = 'PrivacyInfo.xcprivacy'
    reference = group.files.find { |entry| entry.path == manifest } || group.new_file(manifest)
    unless target.resources_build_phase.files_references.include?(reference)
      target.resources_build_phase.add_file_reference(reference)
    end
  end
  dependency = target.package_product_dependencies.find { |entry| entry.product_name == 'ProbeCore' }
  unless dependency
    dependency = project.new(Xcodeproj::Project::Object::XCSwiftPackageProductDependency)
    dependency.package = package
    dependency.product_name = 'ProbeCore'
    target.package_product_dependencies << dependency
  end
  unless target.frameworks_build_phase.files.any? { |entry| entry.product_ref == dependency }
    build_file = project.new(Xcodeproj::Project::Object::PBXBuildFile)
    build_file.product_ref = dependency
    target.frameworks_build_phase.files << build_file
  end
  target.build_configurations.each do |configuration|
    configuration.build_settings['IPHONEOS_DEPLOYMENT_TARGET'] = '17.0'
    configuration.build_settings['SWIFT_VERSION'] = '5.0'
    if disposable_photos && configuration.name == 'Debug'
      configuration.build_settings['SWIFT_ACTIVE_COMPILATION_CONDITIONS[sdk=iphonesimulator*]'] =
        conditions
    end
    configuration.build_settings['ENABLE_USER_SCRIPT_SANDBOXING'] = 'NO'
    configuration.build_settings['PRODUCT_BUNDLE_IDENTIFIER'] = directory == 'Runner' ?
      'com.vxtiglitch.metadataeditor' : 'com.vxtiglitch.metadataeditor.RunnerTests'
  end
end
project.build_configurations.each do |configuration|
  configuration.build_settings['IPHONEOS_DEPLOYMENT_TARGET'] = '17.0'
end
# The launcher tests may only build for the disposable simulator. Do not
# link them into Runner or set entitlements on the shipped device target.
ui = project.targets.find { |target| target.name == 'RunnerUITests' }
unless ui
  ui = project.new_target(:ui_test_bundle, 'RunnerUITests', :ios, '17.0', nil, :swift)
  ui.add_dependency(runner)
  group = project.main_group.new_group('RunnerUITests', 'RunnerUITests')
  ui.source_build_phase.add_file_reference(group.new_file('LaunchTests.swift'))
end
if remote_qa
  group = project.main_group.groups.find { |entry| entry.path == 'RunnerUITests' }
  abort 'Missing UI group.' unless group
  Dir.glob(ios.join('RunnerUITests', '*.swift').to_s).sort.each do |path|
    name = File.basename(path)
    reference = group.files.find { |entry| entry.path == name } || group.new_file(name)
    ui.source_build_phase.add_file_reference(reference) unless ui.source_build_phase.files_references.include?(reference)
  end
  holder = project.main_group.groups.find { |entry| entry.path == 'Runner' }
  name = '../RunnerTests/SimulatorProvider.swift'
  provider = holder.files.find { |entry| entry.path == name } || holder.new_file(name)
  runner.source_build_phase.add_file_reference(provider) unless runner.source_build_phase.files_references.include?(provider)
end
ui.build_configurations.each do |configuration|
  if disposable_photos && configuration.name == 'Debug'
    configuration.build_settings['SWIFT_ACTIVE_COMPILATION_CONDITIONS'] = conditions
  end
  configuration.build_settings.merge!(
    'IPHONEOS_DEPLOYMENT_TARGET' => '17.0',
    'SUPPORTED_PLATFORMS' => 'iphonesimulator',
    'SWIFT_VERSION' => '5.0',
    'TEST_TARGET_NAME' => 'Runner',
    'PRODUCT_BUNDLE_IDENTIFIER' => 'com.vxtiglitch.metadataeditor.RunnerUITests',
    'PRODUCT_NAME' => 'RunnerUITests',
    'GENERATE_INFOPLIST_FILE' => 'YES',
    'SKIP_INSTALL' => 'YES'
  )
end
project.save
# If the target is unnamed, Xcode gives the directory and the executable
# the same path (-Runner.app/PlugIns/.xctest). Check the saved settings too.
saved_ui = Xcodeproj::Project.open(ios.join('Runner.xcodeproj')).targets.find { |target| target.uuid == ui.uuid }
abort 'Missing simulator launch target' unless saved_ui && !saved_ui.build_configurations.empty?
saved_ui.build_configurations.each do |configuration|
  settings = configuration.build_settings
  abort 'Missing simulator launch product' unless settings['PRODUCT_NAME'] == 'RunnerUITests' &&
                                                 settings['TEST_TARGET_NAME'] == runner.name &&
                                                 settings['SUPPORTED_PLATFORMS'] == 'iphonesimulator'
end
scheme_path = ios.join('Runner.xcodeproj/xcshareddata/xcschemes/Runner.xcscheme').to_s
unless File.read(scheme_path).include?(ui.uuid)
  scheme = Xcodeproj::XCScheme.new(scheme_path)
  scheme.add_build_target(ui, false)
  scheme.add_test_target(ui)
  scheme.save!
end
puts "Synced #{runner.source_build_phase.files.count} app sources and #{tests.source_build_phase.files.count} test sources."
puts "ProbeCore resolved from #{ios.join('../..').cleanpath}, xcodeproj #{Xcodeproj::VERSION}."
