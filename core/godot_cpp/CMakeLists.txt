cmake_minimum_required(VERSION 3.10...3.17)

include(cmake/godotcpp.cmake)

godotcpp_options()

if(NOT PROJECT_NAME)
    set(GODOTCPP_IS_TOP_LEVEL ON)
endif()

project(
    godot-cpp
    VERSION 4.5
    DESCRIPTION "C++ bindings for the Godot Engine's GDExtensions API."
    HOMEPAGE_URL "https://github.com/godotengine/godot-cpp"
    LANGUAGES CXX
)

compiler_detection()
godotcpp_generate()

set_property(GLOBAL PROPERTY USE_FOLDERS ON)
