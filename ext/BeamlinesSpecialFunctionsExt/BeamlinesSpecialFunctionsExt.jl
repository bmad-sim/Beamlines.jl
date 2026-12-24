module BeamlinesSpecialFunctionsExt
import SpecialFunctions: erf, erfc, erfcx, erfi
using Beamlines: DefExpr

# DefExpr
for t in (:erf, :erfc, :erfcx, :erfi)
  @eval $t(d::DefExpr) = DefExpr(() -> $t(d()))
end

end
