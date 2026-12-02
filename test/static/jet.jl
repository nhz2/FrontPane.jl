# Look for dynamic dispatch (runtime dispatch, boxed captured variables, ...)
# in FrontPane and in an example's code that the example's `main` can call:
# what `juliac --trim` cannot compile. Run through `test/static/check.sh jet`,
# which gives the example's name.
#
# Only reports in FrontPane and the example count. Base has some on error and
# logging paths (showing a type in an error message, say) that trim accepts.
using JET
using FrontPane

const EXAMPLE = Symbol(only(ARGS))
@eval using $EXAMPLE
const example = getfield(Main, EXAMPLE)

result = report_opt(example.main, (Vector{String},); target_modules = (FrontPane, example))
show(stdout, result)
println()
exit(isempty(JET.get_reports(result)) ? 0 : 1)
