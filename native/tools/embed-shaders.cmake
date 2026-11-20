# Writes shaders.inc: each pipeline's HLSL after common.hlsl, as one C++ raw
# string. Run by the build (cmake -P) whenever a shader changes.
#   -DSRC=<shaders dir> -DOUT=<file>
file(READ "${SRC}/common.hlsl" common)
set(out "// Generated from native/shaders/*.hlsl by tools/embed-shaders.cmake. Do not edit.\n")
foreach(pair IN ITEMS "solid;kSolidHlsl" "translucent;kTranslucentHlsl" "stroke;kStrokeHlsl" "composite;kCompositeHlsl")
    list(GET pair 0 name)
    list(GET pair 1 symbol)
    file(READ "${SRC}/${name}.hlsl" body)
    string(APPEND out "const char *const ${symbol} = R\"draw3d_hlsl(\n${common}\n${body})draw3d_hlsl\";\n")
endforeach()
file(WRITE "${OUT}.tmp" "${out}")
file(COPY_FILE "${OUT}.tmp" "${OUT}" ONLY_IF_DIFFERENT)
file(REMOVE "${OUT}.tmp")
