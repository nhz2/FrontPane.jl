# Look for dynamic dispatch (runtime dispatch, boxed captured variables, ...)
# in FrontPane and TriangleDemo code that `TriangleDemo.main` can call: what
# `juliac --trim` cannot compile. Run through `test/static/check.sh jet`.
#
# Only reports in FrontPane and TriangleDemo count. Base has some on error and
# logging paths (showing a type in an error message, say) that trim accepts.
using JET
using TriangleDemo
using FrontPane

result = @report_opt target_modules = (FrontPane, TriangleDemo) TriangleDemo.main(String[])
show(stdout, result)
println()
exit(isempty(JET.get_reports(result)) ? 0 : 1)
