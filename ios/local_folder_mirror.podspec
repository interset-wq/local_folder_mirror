Pod::Spec.new do |s|
  s.name             = 'local_folder_mirror'
  s.version          = '0.1.0'
  s.summary          = 'Persistent folder authorization and incremental mirroring for Flutter.'
  s.description      = <<-DESC
iOS security-scoped bookmark authorization for local_folder_mirror: pick a
folder, persist a security-scoped bookmark, start/stop scoped access and
release grants.
                       DESC
  s.homepage         = 'https://github.com/interset-wq/local_folder_mirror'
  s.license          = { :file => '../LICENSE' }
  s.author           = { 'interset-wq' => 'https://github.com/interset-wq' }
  s.source           = { :path => '.' }
  s.source_files     = 'local_folder_mirror/Sources/local_folder_mirror/**/*.swift'
  s.resource_bundles = {
    'local_folder_mirror_privacy' => [
      'local_folder_mirror/Sources/local_folder_mirror/PrivacyInfo.xcprivacy'
    ]
  }
  s.dependency 'Flutter'
  s.platform         = :ios, '14.0'
  s.pod_target_xcconfig = {
    'DEFINES_MODULE' => 'YES',
    'EXCLUDED_ARCHS[sdk=iphonesimulator*]' => 'i386'
  }
  s.swift_version    = '5.0'
  s.static_framework = true
end
