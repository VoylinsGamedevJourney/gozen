# Find Requirements
if(APPLE)
    set(CMAKE_OSX_SYSROOT $ENV{SDKROOT})
endif(APPLE)

#[=============================[ MacOS Options ]=============================]
function(macos_options)
    #[[ Options from SCons
    TODO macos_deployment_target: macOS deployment target
        Default: 'default'

    TODO macos_sdk_path: macOS SDK path
        Default: ''

    TODO osxcross_sdk: OSXCross SDK version
        Default: if has_osxcross(): "darwin16" else None
    ]]
endfunction()

#[===========================[ Target Generation ]===========================]
function(macos_generate)
    target_compile_definitions(godot-cpp PUBLIC MACOS_ENABLED UNIX_ENABLED)

    common_compiler_flags()
endfunction()
