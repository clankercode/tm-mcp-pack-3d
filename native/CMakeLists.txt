cmake_minimum_required(VERSION 3.16)
project(draw3d LANGUAGES CXX)

if(NOT WIN32 OR NOT CMAKE_SIZEOF_VOID_P EQUAL 8)
    message(FATAL_ERROR "Draw3D is a Windows x64 DLL; use just native-build with mingw-w64.")
endif()

set(CMAKE_CXX_STANDARD 17)
set(CMAKE_CXX_STANDARD_REQUIRED ON)
set(CMAKE_CXX_EXTENSIONS OFF)

function(draw3d_target target)
    target_include_directories(${target} PRIVATE include)
    target_compile_definitions(${target} PRIVATE WIN32_LEAN_AND_MEAN NOMINMAX)
    target_compile_options(${target} PRIVATE -O2 -fno-exceptions -fno-rtti -fno-threadsafe-statics
                           -Wall -Wextra -Wformat=2 -Werror=format -Wno-cast-function-type)
endfunction()

# DEV-only texture debugging (spec 09): D3_DebugTexture, absent from the release DLL and its oracle.
option(DRAW3D_DEBUG_TEXTURES "DEV-only D3_DebugTexture export (the DEV staging build)" OFF)

# Shaders are HLSL files embedded as strings and compiled at the first draw.
# With DRAW3D_DEBUG_TEXTURES the common block is also emitted on its own
# (kCommonHlsl): the DEV-only inset and sample shaders compose from it.
set(DRAW3D_SHADERS shaders/common.hlsl shaders/solid.hlsl shaders/translucent.hlsl shaders/stroke.hlsl
    shaders/composite.hlsl)
set(DRAW3D_SHADERS_INC "${CMAKE_BINARY_DIR}/generated/shaders.inc")
add_custom_command(OUTPUT "${DRAW3D_SHADERS_INC}"
    COMMAND "${CMAKE_COMMAND}" -DSRC=${CMAKE_SOURCE_DIR}/shaders -DOUT=${DRAW3D_SHADERS_INC}
            -DDEBUG_TEXTURES=$<BOOL:${DRAW3D_DEBUG_TEXTURES}>
            -P "${CMAKE_SOURCE_DIR}/tools/embed-shaders.cmake"
    DEPENDS ${DRAW3D_SHADERS} tools/embed-shaders.cmake VERBATIM)
set(DRAW3D_IMAGE_SOURCES src/core.cpp src/registry.cpp src/bind.cpp src/compiler.cpp src/state_save.cpp
    src/packet.cpp src/pipelines.cpp src/pass.cpp "${DRAW3D_SHADERS_INC}")

if(DRAW3D_DEBUG_TEXTURES)
    list(APPEND DRAW3D_IMAGE_SOURCES src/debug_textures.cpp)
endif()
add_library(draw3d SHARED ${DRAW3D_IMAGE_SOURCES})
if(DRAW3D_DEBUG_TEXTURES)
    target_compile_definitions(draw3d PRIVATE DRAW3D_DEBUG_TEXTURES)
endif()
draw3d_target(draw3d)
target_include_directories(draw3d PRIVATE src "${CMAKE_BINARY_DIR}/generated")
target_compile_definitions(draw3d PRIVATE DRAW3D_EXPORTS)
# All D3D11 calls are virtual, and the shader compiler is loaded lazily.
target_link_options(draw3d PRIVATE -nostdlib++ -static-libgcc -static-libstdc++ -s
                    -Wl,--exclude-libs,ALL -Wl,--no-insert-timestamp) # reproducible: the DLL name is its content hash
set_target_properties(draw3d PROPERTIES PREFIX "" WINDOWS_EXPORT_ALL_SYMBOLS OFF)

# Only the standalone test hosts load these fixtures, never the renderer.
foreach(runtime IN ITEMS d3d11 dxgi)
    add_library(fake_${runtime} SHARED test/fake_runtime.cpp)
    draw3d_target(fake_${runtime})
    target_link_libraries(fake_${runtime} PRIVATE dxguid uuid)
    target_link_options(fake_${runtime} PRIVATE -static)
    set_target_properties(fake_${runtime} PROPERTIES PREFIX "" OUTPUT_NAME "${runtime}"
                          RUNTIME_OUTPUT_DIRECTORY "${CMAKE_BINARY_DIR}/fake")
endforeach()
target_compile_definitions(fake_dxgi PRIVATE D3_FAKE_DXGI)

function(draw3d_test name)
    add_executable(draw3d_${name} ${ARGN})
    draw3d_target(draw3d_${name})
    target_include_directories(draw3d_${name} PRIVATE test)
    target_link_options(draw3d_${name} PRIVATE -static)
endfunction()

draw3d_test(unit test/unit/bind_checks.cpp)
# packet.cpp needs no D3D or image state; the host links its own copy to
# observe the one-shot claim without a test-only DLL export.
draw3d_test(packet test/unit/packet_test.cpp src/packet.cpp)
target_include_directories(draw3d_packet PRIVATE src)
target_compile_definitions(draw3d_packet PRIVATE DRAW3D_PACKET_SEAMS)
draw3d_test(lifecheck test/lifecheck.cpp)
draw3d_test(loadcheck test/loadcheck.cpp)
draw3d_test(real_device test/real_device.cpp)
target_link_libraries(draw3d_real_device PRIVATE d3d11 user32)

# Render tests: the image sources compiled again with the test-only seams
# (offscreen target, forced failures), linked into the host. The shipped DLL
# is built without DRAW3D_TEST_SEAMS. rt_debug.cpp covers itself only in a
# DRAW3D_DEBUG_TEXTURES build (the whole file is guarded).
draw3d_test(render test/render/render_harness.cpp test/render/rt_draw.cpp test/render/rt_frame.cpp
            test/render/rt_state.cpp test/render/rt_debug.cpp test/render/rt_dll.cpp ${DRAW3D_IMAGE_SOURCES})
target_include_directories(draw3d_render PRIVATE src test/render "${CMAKE_BINARY_DIR}/generated")
target_compile_definitions(draw3d_render PRIVATE DRAW3D_EXPORTS DRAW3D_TEST_SEAMS)
if(DRAW3D_DEBUG_TEXTURES)
    target_compile_definitions(draw3d_render PRIVATE DRAW3D_DEBUG_TEXTURES)
endif()
target_link_libraries(draw3d_render PRIVATE d3d11 dxguid uuid user32)
target_link_options(draw3d_render PRIVATE -Wl,--exclude-all-symbols)
