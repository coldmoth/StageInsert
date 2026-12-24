cmake_minimum_required(VERSION 3.22)
project(StageInsertEngine LANGUAGES C CXX)

if(NOT APPLE OR NOT CMAKE_SYSTEM_NAME STREQUAL "Darwin")
    message(FATAL_ERROR "StageInsertEngine requires macOS")
endif()

set(CMAKE_CXX_STANDARD 20)
set(CMAKE_CXX_STANDARD_REQUIRED ON)
set(CMAKE_CXX_EXTENSIONS OFF)

if(EXISTS "${CMAKE_CURRENT_SOURCE_DIR}/../third_party/JUCE/CMakeLists.txt")
    add_subdirectory(../third_party/JUCE juce EXCLUDE_FROM_ALL)
else()
    include(FetchContent)
    FetchContent_Declare(JUCE
        GIT_REPOSITORY https://github.com/juce-framework/JUCE.git
        GIT_TAG 9.0.7
        GIT_SHALLOW TRUE)
    FetchContent_MakeAvailable(JUCE)
endif()

add_library(StageInsertEngineObjects OBJECT
    src/AudioGraph.cpp
    src/AudioWorkgroupPool.cpp
    src/ChainProcessor.cpp
    src/CoreAudioMonitor.cpp
    src/EditorSession.cpp
    src/EngineCore.cpp
    src/PluginHost.cpp
    src/StageInsertEngine.cpp)
set_target_properties(StageInsertEngineObjects PROPERTIES POSITION_INDEPENDENT_CODE ON)
target_include_directories(StageInsertEngineObjects PUBLIC ../Bridge/include)
target_compile_definitions(StageInsertEngineObjects PUBLIC
    JUCE_PLUGINHOST_AU=1
    JUCE_PLUGINHOST_VST3=1
    JUCE_WEB_BROWSER=0
    JUCE_USE_CURL=0
    JUCE_DISPLAY_SPLASH_SCREEN=0
    JUCE_STANDALONE_APPLICATION=0)
target_link_libraries(StageInsertEngineObjects PRIVATE
    juce::juce_audio_devices
    juce::juce_audio_processors
    juce::juce_dsp
    juce::juce_gui_basics
    juce::juce_gui_extra
    "-framework CoreAudioKit")

add_library(StageInsertEngine SHARED)
target_link_libraries(StageInsertEngine PRIVATE StageInsertEngineObjects)
target_include_directories(StageInsertEngine PUBLIC ../Bridge/include)
set_target_properties(StageInsertEngine PROPERTIES
    INSTALL_NAME_DIR "@rpath"
    BUILD_WITH_INSTALL_RPATH ON
    BUILD_WITH_INSTALL_NAME_DIR ON)
file(GENERATE OUTPUT "${CMAKE_CURRENT_BINARY_DIR}/StageInsertEngine.exports" CONTENT "_si_engine_*\n")
target_link_options(StageInsertEngine PRIVATE
    "LINKER:-exported_symbols_list,${CMAKE_CURRENT_BINARY_DIR}/StageInsertEngine.exports")
set_property(TARGET StageInsertEngine APPEND PROPERTY LINK_DEPENDS
    "${CMAKE_CURRENT_BINARY_DIR}/StageInsertEngine.exports")

add_executable(StageInsertScanner src/ScannerMain.cpp)
target_link_libraries(StageInsertScanner PRIVATE StageInsertEngine)
set_target_properties(StageInsertScanner PROPERTIES
    BUILD_WITH_INSTALL_RPATH ON
    INSTALL_RPATH "@executable_path;@executable_path/../Frameworks")

enable_testing()
add_executable(StageInsertEngineTests ../Tests/EngineTests.cpp)
target_include_directories(StageInsertEngineTests PRIVATE src
    $<TARGET_PROPERTY:StageInsertEngineObjects,INCLUDE_DIRECTORIES>)
target_compile_definitions(StageInsertEngineTests PRIVATE
    $<TARGET_PROPERTY:StageInsertEngineObjects,COMPILE_DEFINITIONS>)
target_link_libraries(StageInsertEngineTests PRIVATE StageInsertEngineObjects)
add_test(NAME StageInsertEngineTests COMMAND StageInsertEngineTests)

add_executable(StageInsertStressTests ../Tests/StressTests.cpp)
target_include_directories(StageInsertStressTests PRIVATE src
    $<TARGET_PROPERTY:StageInsertEngineObjects,INCLUDE_DIRECTORIES>)
target_compile_definitions(StageInsertStressTests PRIVATE
    $<TARGET_PROPERTY:StageInsertEngineObjects,COMPILE_DEFINITIONS>)
target_link_libraries(StageInsertStressTests PRIVATE StageInsertEngineObjects)
add_test(NAME StageInsertStressTests COMMAND StageInsertStressTests)
set_tests_properties(StageInsertStressTests PROPERTIES TIMEOUT 10)
