platform :ios, '17.0'
source 'https://github.com/CocoaPods/Specs.git'
use_frameworks!

project 'CrazyDashboard', {
  'Debug' => :debug,
  'Release' => :release,
  'Debug-Unsigned' => :debug,
  'Debug-Free' => :debug
}

post_install do |installer|

    installer.pods_project.targets.each do |target|

      target.build_configurations.each do |config|
        config.build_settings["EXCLUDED_ARCHS[sdk=iphonesimulator*]"] = "arm64"
        config.build_settings.delete 'IPHONEOS_DEPLOYMENT_TARGET'
      end
      target.respond_to?(:product_type) and target.product_type == "com.apple.product-type.bundle"
            target.build_configurations.each do |config|
                config.build_settings['CODE_SIGNING_ALLOWED'] = 'NO'
      end
  end

end

pre_install do |installer|
Pod::Installer::Xcode::TargetValidator.send(:define_method, :verify_no_static_framework_transitive_dependencies) {}
end

def shared_pods
  ### DEBUG
  pod 'LookinServer', :subspecs => ['Swift'], :configurations => ['Debug']
  pod 'Bugly'

  # PTools is provided by the local SwiftPM compatibility package.

  pod 'AMapSearch-NO-IDFA'
  pod 'AMapLocation-NO-IDFA'
  pod 'AMapNavi-NO-IDFA'
  pod 'FlagKit'
end

target 'PTSpeed' do
  shared_pods
end
