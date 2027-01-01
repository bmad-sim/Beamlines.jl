module BeamlinesSpecialFunctionsExt
import SpecialFunctions: erf, erfc, erfcx, erfi
using Beamlines: DefExpr, NULL_CONTEXT

# DefExpr
for t in (:erf, :erfc, :erfcx, :erfi)
  @eval $t(d::DefExpr) = DefExpr((c=NULL_CONTEXT)-> $t(d(c)))
end

end
