# Deterministic CI patch for the Flutter-generated iOS project.
#
# Run AFTER `flutter create` scaffolding and AFTER the workflow has
# staged:
#   ios/Frameworks/*.framework        (UTM ios-tci sysroot Frameworks/)
#   ios/Runner/qemu/                  (sysroot share/qemu, folder resource)
#   ios/Runner/Ubuntu.utm/            (config.plist + Data/ubuntu.qcow2)
#   ios/Runner/QemuBridge.swift
#   ios/Runner/UbuntuVMController.swift
#
# It wires, idempotently:
#   - QemuBridge + UbuntuVMController into the Runner target sources
#   - QemuBridge registration in AppDelegate.swift
#   - QEMUKit SPM dependency (pinned revision, same as UTM 5.0.9)
#   - embed+sign all staged sysroot frameworks (QEMU is dlopen'ed, so
#     qemu-aarch64-softmmu is embedded but NOT linked, exactly as UTM
#     does; only glib-2.0.0 is linked, for QEMUKit's glib symbols)
#   - FRAMEWORK_SEARCH_PATHS / LD_RUNPATH_SEARCH_PATHS
#   - Ubuntu.utm + qemu folder resources
#   - IPHONEOS_DEPLOYMENT_TARGET 15.0 (sysroot SDKMINVER)
#
# Usage: ruby ios/ci_patch.rb   (requires the `xcodeproj` gem)

require 'xcodeproj'
require 'fileutils'

QEMUKIT_URL = 'https://github.com/utmapp/QEMUKit.git'
QEMUKIT_REVISION = '0a62428bba7b246d36a4852cddc4d5c79d98fafb'

ios_dir = File.expand_path(__dir__)
project_path = File.join(ios_dir, 'Runner.xcodeproj')
project = Xcodeproj::Project.open(project_path)
target = project.targets.find { |t| t.name == 'Runner' }
abort 'Runner target not found' unless target
runner_group = project.main_group['Runner'] || project.main_group.new_group('Runner', 'Runner')

def find_or_add_file(group, path, name = nil)
  existing = group.files.find { |f| f.path == path || f.display_name == (name || File.basename(path)) }
  return existing if existing
  ref = group.new_reference(path)
  ref.name = name if name
  ref
end

# --- Swift sources -----------------------------------------------------
%w[QemuBridge.swift UbuntuVMController.swift].each do |name|
  path = File.join(ios_dir, 'Runner', name)
  abort "missing #{path}" unless File.exist?(path)
  ref = find_or_add_file(runner_group, name)
  unless target.source_build_phase.files_references.include?(ref)
    target.source_build_phase.add_file_reference(ref, true)
  end
end

# --- AppDelegate registration -------------------------------------------
# Flutter >= 3.41 (UIScene template) registers plugins in
# didInitializeImplicitFlutterEngine via
# GeneratedPluginRegistrant.register(with: engineBridge.pluginRegistry);
# older templates use register(with: self) in didFinishLaunching.
# Try both anchors (plus looser fallbacks), each with the matching
# registrar expression. Dump AppDelegate.swift on failure so the next
# iteration is diagnosable from the CI log alone.
app_delegate = File.join(ios_dir, 'Runner', 'AppDelegate.swift')
src = File.read(app_delegate)
unless src.include?('QemuBridge.register')
  anchors = [
    # [anchor regex, registrar expression]
    [/GeneratedPluginRegistrant\.register\(with:\s*engineBridge\.pluginRegistry\)/,
     'engineBridge.pluginRegistry.registrar(forPlugin: "QemuBridge")'],
    [/GeneratedPluginRegistrant\.register\(with:\s*self\)/,
     'self.registrar(forPlugin: "QemuBridge")'],
    [/GeneratedPluginRegistrant\.register\(with:\s*([A-Za-z0-9_.]+)\)/,
     nil], # generic: registrar off the captured registry expression
  ]
  patched = false
  anchors.each do |regex, registrar_expr|
    match = src.match(regex)
    next unless match
    registrar_expr ||= %(#{match[1]}.registrar(forPlugin: "QemuBridge"))
    injection = <<~SWIFT.chomp
      #{match[0]}
          if let registrar = #{registrar_expr} {
            QemuBridge.register(with: registrar)
          }
    SWIFT
    src = src.sub(match[0], injection)
    patched = true
    break
  end
  unless patched
    warn 'AppDelegate anchor not found; AppDelegate.swift follows:'
    warn src
    abort 'AppDelegate anchor not found'
  end
  File.write(app_delegate, src)
end

# --- QEMUKit SPM dependency ----------------------------------------------
package_ref = project.root_object.package_references.find do |ref|
  ref.respond_to?(:repositoryURL) && ref.repositoryURL == QEMUKIT_URL
end
unless package_ref
  package_ref = project.new(Xcodeproj::Project::Object::XCRemoteSwiftPackageReference)
  package_ref.repositoryURL = QEMUKIT_URL
  package_ref.requirement = { 'kind' => 'revision', 'revision' => QEMUKIT_REVISION }
  project.root_object.package_references << package_ref
end

product_dep = target.package_product_dependencies.find { |d| d.product_name == 'QEMUKit' }
unless product_dep
  product_dep = project.new(Xcodeproj::Project::Object::XCSwiftPackageProductDependency)
  product_dep.package = package_ref
  product_dep.product_name = 'QEMUKit'
  target.package_product_dependencies << product_dep
end
unless target.frameworks_build_phase.files.any? { |f| f.product_ref == product_dep }
  build_file = project.new(Xcodeproj::Project::Object::PBXBuildFile)
  build_file.product_ref = product_dep
  target.frameworks_build_phase.files << build_file
end

# --- Sysroot frameworks: embed all, link glib only -----------------------
frameworks_dir = File.join(ios_dir, 'Frameworks')
framework_paths = Dir.glob(File.join(frameworks_dir, '*.framework')).sort
abort "no frameworks staged in #{frameworks_dir}" if framework_paths.empty?
abort 'qemu-aarch64-softmmu.framework not staged' unless
  framework_paths.any? { |p| File.basename(p) == 'qemu-aarch64-softmmu.framework' }

frameworks_group = project.main_group['Frameworks'] ||
                   project.main_group.new_group('Frameworks', 'Frameworks')
embed_phase = target.copy_files_build_phases.find { |p| p.name == 'Embed Frameworks' }
unless embed_phase
  embed_phase = project.new(Xcodeproj::Project::Object::PBXCopyFilesBuildPhase)
  embed_phase.name = 'Embed Frameworks'
  embed_phase.symbol_dst_subfolder_spec = :frameworks
  target.build_phases << embed_phase
end

framework_paths.each do |path|
  name = File.basename(path)
  ref = find_or_add_file(frameworks_group, name)
  ref.last_known_file_type = 'wrapper.framework'
  unless embed_phase.files_references.include?(ref)
    build_file = embed_phase.add_file_reference(ref, true)
    build_file.settings = { 'ATTRIBUTES' => %w[CodeSignOnCopy RemoveHeadersOnCopy] }
  end
  # QEMUKit needs glib symbols at link time; everything else is
  # reached through qemu-aarch64-softmmu's dyld closure at dlopen.
  if name == 'glib-2.0.0.framework' &&
     !target.frameworks_build_phase.files_references.include?(ref)
    target.frameworks_build_phase.add_file_reference(ref, true)
  end
end

# --- Folder resources: Ubuntu.utm + qemu ---------------------------------
{ 'Ubuntu.utm' => 'Ubuntu.utm', 'qemu' => 'qemu' }.each do |dir_name, display|
  path = File.join(ios_dir, 'Runner', dir_name)
  abort "missing resource #{path}" unless File.directory?(path)
  ref = find_or_add_file(runner_group, dir_name, display)
  ref.last_known_file_type = 'folder'
  unless target.resources_build_phase.files_references.include?(ref)
    target.resources_build_phase.add_file_reference(ref, true)
  end
end

# --- Build settings --------------------------------------------------------
target.build_configurations.each do |config|
  settings = config.build_settings
  settings['IPHONEOS_DEPLOYMENT_TARGET'] = '15.0'
  search = Array(settings['FRAMEWORK_SEARCH_PATHS'] || ['$(inherited)'])
  search << '$(PROJECT_DIR)/Frameworks' unless search.include?('$(PROJECT_DIR)/Frameworks')
  settings['FRAMEWORK_SEARCH_PATHS'] = search
  runpath = Array(settings['LD_RUNPATH_SEARCH_PATHS'] || ['$(inherited)'])
  runpath << '@executable_path/Frameworks' unless runpath.include?('@executable_path/Frameworks')
  settings['LD_RUNPATH_SEARCH_PATHS'] = runpath
  # Unsigned CI build; Sideloadly re-signs everything on install.
  settings['CODE_SIGNING_ALLOWED'] = 'NO'
end

project.save
puts "ci_patch: OK (#{framework_paths.count} frameworks embedded)"
