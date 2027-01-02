cmake_minimum_required(VERSION 3.22)
project(StageInsertEngine LANGUAGES C CXX)

if(NOT WIN32 AND NOT (APPLE AND CMAKE_SYSTEM_NAME STREQUAL "Darwin"))
    message(FATAL_ERROR "StageInsertEngine requires macOS or Windows")
endif()

set(CMAKE_CXX_STANDARD 20)
set(CMAKE_CXX_STANDARD_REQUIRED ON)
set(CMAKE_CXX_EXTENSIONS OFF)

set(STAGEINSERT_ASIO_SDK_DIR "" CACHE PATH "ASIO SDK directory containing iasiodrv.h (optional)")
if(WIN32)
    set(CMAKE_RUNTIME_OUTPUT_DIRECTORY "${CMAKE_CURRENT_BINARY_DIR}")
    add_compile_definitions(NOMINMAX WIN32_LEAN_AND_MEAN _CRT_SECURE_NO_WARNINGS)
endif()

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
    src/PluginHost.cpp)
set_target_properties(StageInsertEngineObjects PROPERTIES POSITION_INDEPENDENT_CODE ON)
target_include_directories(StageInsertEngineObjects PUBLIC ../Bridge/include)
target_compile_definitions(StageInsertEngineObjects PUBLIC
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
    juce::juce_gui_extra)

if(APPLE)
    target_sources(StageInsertEngineObjects PRIVATE src/StageInsertEngine.cpp)
    target_compile_definitions(StageInsertEngineObjects PUBLIC JUCE_PLUGINHOST_AU=1)
    target_link_libraries(StageInsertEngineObjects PRIVATE "-framework CoreAudioKit")
else()
    target_compile_definitions(StageInsertEngineObjects PUBLIC
        JUCE_PLUGINHOST_AU=0 JUCE_WASAPI=1 JUCE_DIRECTSOUND=0)
    if(STAGEINSERT_ASIO_SDK_DIR AND IS_DIRECTORY "${STAGEINSERT_ASIO_SDK_DIR}")
        target_compile_definitions(StageInsertEngineObjects PRIVATE JUCE_ASIO=1 JUCE_ASIO_USE_EXTERNAL_SDK=1)
        target_include_directories(StageInsertEngineObjects PRIVATE "${STAGEINSERT_ASIO_SDK_DIR}")
    else()
        target_compile_definitions(StageInsertEngineObjects PRIVATE JUCE_ASIO=0)
    endif()
    target_link_libraries(StageInsertEngineObjects PRIVATE avrt Synchronization)
    if(MSVC)
        target_compile_options(StageInsertEngineObjects PRIVATE /bigobj)
    endif()
endif()

add_library(StageInsertEngine SHARED)
target_link_libraries(StageInsertEngine PRIVATE StageInsertEngineObjects)
target_include_directories(StageInsertEngine PUBLIC ../Bridge/include)
if(APPLE)
    set_target_properties(StageInsertEngine PROPERTIES
        INSTALL_NAME_DIR "@rpath"
        BUILD_WITH_INSTALL_RPATH ON
        BUILD_WITH_INSTALL_NAME_DIR ON)
    file(GENERATE OUTPUT "${CMAKE_CURRENT_BINARY_DIR}/StageInsertEngine.exports" CONTENT "_si_engine_*\n")
    target_link_options(StageInsertEngine PRIVATE
        "LINKER:-exported_symbols_list,${CMAKE_CURRENT_BINARY_DIR}/StageInsertEngine.exports")
    set_property(TARGET StageInsertEngine APPEND PROPERTY LINK_DEPENDS
        "${CMAKE_CURRENT_BINARY_DIR}/StageInsertEngine.exports")
else()
    # Compile the bridge separately for the DLL and the statically linked tests.
    target_sources(StageInsertEngine PRIVATE src/StageInsertEngine.cpp)
    target_include_directories(StageInsertEngine PRIVATE
        $<TARGET_PROPERTY:StageInsertEngineObjects,INCLUDE_DIRECTORIES>)
    target_compile_definitions(StageInsertEngine PRIVATE SI_ENGINE_EXPORTS
        $<TARGET_PROPERTY:StageInsertEngineObjects,COMPILE_DEFINITIONS>)
endif()

add_executable(StageInsertScanner src/ScannerMain.cpp)
target_link_libraries(StageInsertScanner PRIVATE StageInsertEngine)
if(APPLE)
    set_target_properties(StageInsertScanner PROPERTIES
        BUILD_WITH_INSTALL_RPATH ON
        INSTALL_RPATH "@executable_path;@executable_path/../Frameworks")
endif()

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

if(WIN32)
    foreach(test_target IN ITEMS StageInsertEngineTests StageInsertStressTests)
        target_sources(${test_target} PRIVATE src/StageInsertEngine.cpp)
        target_compile_definitions(${test_target} PRIVATE SI_ENGINE_STATIC)
    endforeach()
endif()
