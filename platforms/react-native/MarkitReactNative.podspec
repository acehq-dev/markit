require 'json'

package = JSON.parse(File.read(File.join(__dir__, 'package.json')))

Pod::Spec.new do |s|
  s.name = 'MarkitReactNative'
  s.version = package['version']
  s.summary = package['description']
  s.license = package['license']
  s.homepage = 'https://github.com/acehq-dev/markit'
  s.author = 'Markit'
  s.source = { :git => 'https://github.com/acehq-dev/markit.git', :tag => "v#{s.version}" }
  s.platforms = { :ios => min_ios_version_supported }
  s.swift_version = '5.9'

  s.source_files = 'ios/**/*.{h,mm,swift}', 'cpp/**/*.{h,cpp}', 'vendor/ios/Sources/**/*.swift'
  # They are C++, which Swift cannot read.
  s.private_header_files = 'ios/**/*.h', 'cpp/**/*.h'
  s.vendored_frameworks = 'vendor/ios/MarkitCore.xcframework'

  s.pod_target_xcconfig = {
    'DEFINES_MODULE' => 'YES',
    'HEADER_SEARCH_PATHS' => '"$(PODS_TARGET_SRCROOT)/cpp"',
    'SWIFT_INCLUDE_PATHS' => '"$(PODS_XCFRAMEWORKS_BUILD_DIR)/MarkitReactNative/Headers"',
  }
  # The library has no code for simulators on Intel.
  excluded = { 'EXCLUDED_ARCHS[sdk=iphonesimulator*]' => 'x86_64' }
  s.pod_target_xcconfig = s.attributes_hash['pod_target_xcconfig'].merge(excluded)
  s.user_target_xcconfig = excluded

  install_modules_dependencies(s)
end
