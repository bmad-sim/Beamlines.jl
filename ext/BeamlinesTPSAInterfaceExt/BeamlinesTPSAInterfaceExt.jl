module BeamlinesTPSAInterfaceExt
import TPSAInterface as TI
using TPSAInterface: AbstractTPS, @FastTPSA
using Beamlines: Species, massof, chargeof, C_LIGHT, DefExpr
import Beamlines: R_to_E, E_to_R, pc_to_R, R_to_pc, E_to_pc, pc_to_E, E_to_v, R_to_v, R_to_gamma,
                  R_to_beta_gamma, dR_to_dpc, dpc_to_dR, dpc_to_dE, dE_to_dpc, scalarize

# Particle energy conversions of TPSs, with the temporaries of the TPSA package
R_to_pc(species::Species, R::AbstractTPS)  = @FastTPSA R*chargeof(species)*C_LIGHT
pc_to_R(species::Species, pc::AbstractTPS) = @FastTPSA pc/C_LIGHT/chargeof(species)
R_to_E(species::Species, R::AbstractTPS)   = @FastTPSA sqrt((R*C_LIGHT*chargeof(species))^2 + massof(species)^2)
pc_to_E(species::Species, pc::AbstractTPS) = @FastTPSA sqrt(pc^2 + massof(species)^2)
function E_to_pc(species::Species, E::AbstractTPS)
  if E < massof(species)
    throw(DomainError(E, "E must be ≥ mass"))
  else
    return @FastTPSA sqrt((E - massof(species))*(E + massof(species)))
  end
end
function E_to_R(species::Species, E::AbstractTPS)
  if E < massof(species)
    throw(DomainError(E, "E must be ≥ mass"))
  else
    return @FastTPSA sqrt((E - massof(species))*(E + massof(species)))/C_LIGHT/chargeof(species)
  end
end
E_to_v(species::Species, E::AbstractTPS)   = @FastTPSA sqrt((E - massof(species))*(E + massof(species))) * C_LIGHT / E
R_to_v(species::Species, R::AbstractTPS)   = @FastTPSA R*C_LIGHT*chargeof(species) * C_LIGHT / sqrt((R*C_LIGHT*chargeof(species))^2 + massof(species)^2)
R_to_gamma(species::Species, R::AbstractTPS)      = @FastTPSA sqrt((R*C_LIGHT*chargeof(species)/massof(species))^2 + 1)
R_to_beta_gamma(species::Species, R::AbstractTPS) = @FastTPSA R*chargeof(species)*C_LIGHT/massof(species)
dR_to_dpc(species::Species, dR::AbstractTPS)  = @FastTPSA dR*chargeof(species)*C_LIGHT
dpc_to_dR(species::Species, dpc::AbstractTPS) = @FastTPSA dpc/C_LIGHT/chargeof(species)
# (the reference, the delta or both a TPS)
for (A, B) in ((AbstractTPS, Any), (Any, AbstractTPS), (AbstractTPS, AbstractTPS))
  @eval begin
    dpc_to_dE(species::Species, pc0::$A, dpc::$B) =
      @FastTPSA dpc*(2*pc0 + dpc) / (sqrt((pc0 + dpc)^2 + massof(species)^2) + sqrt(pc0^2 + massof(species)^2))
    dE_to_dpc(species::Species, E0::$A, dE::$B) =
      @FastTPSA dE*(2*E0 + dE) / (sqrt((E0 + dE - massof(species))*(E0 + dE + massof(species))) +
                                  sqrt((E0 - massof(species))*(E0 + massof(species))))
  end
end

# DefExpr
for t in (:sincu, :sinhcu, :asincu)
  @eval TI.$t(d::DefExpr) = DefExpr(() -> TI.$t(d()))
end

# Scalarize
scalarize(t::AbstractTPS) = TI.scalar(t)

end
