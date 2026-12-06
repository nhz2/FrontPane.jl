# GLSL compiled to SPIR-V by glslangValidator.

const SHADER_STAGES = (:vert, :frag, :comp, :geom, :tesc, :tese)

"""
    GLSLError(log)

`log` is the compiler's output.
"""
struct GLSLError <: Exception
    log::String
end

Base.showerror(io::IO, e::GLSLError) = print(io, "GLSLError: the GLSL does not compile:\n", e.log)

"""
    glsl"..."stage

GLSL source, compiled to SPIR-V where it is written, for [`GPUPipeline`](@ref),
or for the `pCode` of a `VkShaderModuleCreateInfo`.
`stage` is the kind of shader: `vert`, `frag`, `comp`, `geom`, `tesc` or `tese`.
The result is a `Vector{UInt32}`, the same one each time the code runs. The
source is taken as it is written, with no escapes or interpolation, so it is
usually a triple-quoted string. Errors give the line in the Julia file.

```julia
const FRAGMENT_SHADER = glsl\"""
    #version 450
    layout(location = 0) in vec3 in_color;
    layout(location = 0) out vec4 out_color;
    void main() { out_color = vec4(in_color, 1.0); }
    \"""frag
```

For a shader in a file of its own, see [`@glsl_file`](@ref).
"""
macro glsl_str(source::String, stage::String = "")
    file = String(something(__source__.file, :none))
    Symbol(stage) in SHADER_STAGES || throw(ArgumentError(
        "glsl\"...\" at $file:$(__source__.line) needs a stage after the closing quote, " *
        "one of $(join(SHADER_STAGES, ", ")); for example glsl\"...\"vert"))
    # Julia drops a newline right after the opening quotes, so the source
    # usually starts on the line after the macro's.
    line_offset = __source__.line - 1 + _starts_below(file, __source__.line)
    return compile_glsl(source, Symbol(stage), file, line_offset)
end

function _starts_below(file::String, line::Int)
    isfile(file) || return true
    return endswith(rstrip(get(readlines(file), line, "")), "glsl\"\"\"")
end

"""
    @glsl_file "path/name.stage"

The GLSL file at `path`, relative to the file that uses the macro, compiled to
SPIR-V where it is used, for [`GPUPipeline`](@ref). The extension says the kind
of shader: `.vert`, `.frag`, `.comp`, `.geom`, `.tesc` or `.tese`. A package
that uses it is precompiled again when the file changes.

```julia
const VERTEX_SHADER = @glsl_file "shaders/cube.vert"
```

For a shader written in the Julia file itself, see [`@glsl_str`](@ref).
"""
macro glsl_file(path::String)
    directory = __source__.file === nothing ? pwd() : dirname(String(__source__.file))
    file = abspath(directory, path)
    stage = Symbol(lstrip(last(splitext(file)), '.'))
    stage in SHADER_STAGES || throw(ArgumentError(
        "@glsl_file \"$path\": the extension must say the kind of shader, one of " *
        join(("." * String(stage) for stage in SHADER_STAGES), ", ")))
    isfile(file) || throw(ArgumentError("@glsl_file \"$path\": there is no file $file"))
    include_dependency(file)
    return compile_glsl(read(file, String), stage, file)
end

"""
    compile_glsl(source::String, stage::Symbol, file::String = "line", line_offset::Int = 0) -> Vector{UInt32}

`stage` is `:vert`, `:frag`, `:comp`, `:geom`, `:tesc` or `:tese`. Throws a
[`GLSLError`](@ref), whose lines read `file:line`, `line_offset` added.
"""
function compile_glsl(source::String, stage::Symbol, file::String = "line", line_offset::Int = 0)
    stage in SHADER_STAGES || throw(ArgumentError(
        "compile_glsl: the stage must be one of $(join((repr(s) for s in SHADER_STAGES), ", ")), not $(repr(stage))"))
    output = tempname() * ".spv"
    messages = IOBuffer()
    try
        command = `$(glslang_jll.glslangValidator()) -V --quiet --stdin -S $stage -o $output`
        process = run(pipeline(ignorestatus(command); stdin = IOBuffer(source), stdout = messages, stderr = messages))
        if !success(process)
            log = replace(String(take!(messages)),
                r"stdin:\d+:" => m -> "$file:$(parse(Int, m[7:end-1]) + line_offset):")
            throw(GLSLError(log))
        end
        return collect(reinterpret(UInt32, read(output)))
    finally
        rm(output; force = true)
    end
end
