platform :ios, '15.0'
project 'SimpleBookkeeping.xcodeproj'

abstract_target 'LedgerDependencies' do
  use_frameworks! :linkage => :static
  pod 'SnapKit', '5.7.1'
  pod 'WCDB.swift', '2.1.16'

  target 'SimpleBookkeeping' do
    target 'SimpleBookkeepingTests' do
      inherit! :search_paths
    end
  end
  target 'SimpleBookkeepingShare'
end

post_install do |installer|
  installer.pods_project.targets.each do |target|
    target.build_configurations.each do |config|
      config.build_settings['IPHONEOS_DEPLOYMENT_TARGET'] = '15.0'
      config.build_settings['APPLICATION_EXTENSION_API_ONLY'] = 'YES'
    end
  end
end
