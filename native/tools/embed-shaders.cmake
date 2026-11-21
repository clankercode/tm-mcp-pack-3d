# Writes shaders.inc: each pipeline's HLSL after common.hlsl, as one C++ raw
# string. Run by the build (cmake -P) whenever a shader changes.
#   -DSRC=<shaders dir> -DOUT=<file> -DDEBUG_TEXTURES=0|1
# With DEBUG_TEXTURES the common block is also emitted on its own (kCommonHlsl);
# the DEV-only shaders in src/debug_textures.cpp compose from it. A release
# build's generated file is byte-for-byte what it always was, so the release
# DLL keeps its content hash.
file(READ "${SRC}/common.hlsl" common)
set(out "// Generated from native/shaders/*.hlsl by tools/embed-shaders.cmake. Do not edit.\n")
if(DEBUG_TEXTURES)
    string(APPEND out "extern const char *const kCommonHlsl = R\"draw3d_hlsl(\n${common})draw3d_hlsl\";\n")
endif()
foreach(pair IN ITEMS "solid;kSolidHlsl" "translucent;kTranslucentHlsl" "stroke;kStrokeHlsl" "composite;kCompositeHlsl")
    list(GET pair 0 name)
    list(GET pair 1 symbol)
    file(READ "${SRC}/${name}.hlsl" body)
    string(APPEND out "extern const char *const ${symbol} = R\"draw3d_hlsl(\n${common}\n${body})draw3d_hlsl\";\n")
endforeach()
file(WRITE "${OUT}.tmp" "${out}")
file(COPY_FILE "${OUT}.tmp" "${OUT}" ONLY_IF_DIFFERENT)
file(REMOVE "${OUT}.tmp")
