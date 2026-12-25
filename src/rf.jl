"""
    @enumx PhaseRef::UInt8 Accelerating BelowTransition AboveTransition Absolute

Sets what zero `phi0` RF phase means
- `Accelerating`:      Zero phase is the maximum accelerating phase.
- `BelowTransition`:   Zero phase is at the stable zero crossing for particles below transition.
- `AboveTransition`:   Zero phase is at the stable zero crossing for particles above transition.
- `Absolute`:          Zero phase is the bunch reference time `::Bunch.t_ref`.
"""
@enumx PhaseRef::UInt8 Accelerating BelowTransition AboveTransition Absolute

"""
    @enumx RateMeaning::Int8 RFFrequency=false Harmon=true Indeterminate=-1 

Specifies which independent variable is stored in the `RFParams`.
"""
@enumx RateMeaning::Int8 RFFrequency=false Harmon=true Indeterminate=-1 

mutable struct RFParams{T} <: AbstractParams
  rate::T                           # RF frequency in Hz or Harmonic number
  voltage::T                        # Voltage in V 
  phi0::T                           # Phase at reference energy
  const rate_meaning::RateMeaning.T # false = frequency in Hz, true = harmonic number, -1 = Not set
  zero_phase::PhaseRef.T            # Determines the RF phase at phi0 = 0
  traveling_wave::Bool              # Traveling wave or standing wave cavity?
  is_crabcavity::Bool               # Is this a crab cavity?
  function RFParams(args...)
    if args[1] != 0 && args[4] == RateMeaning.Indeterminate
      error("Unable to construct RFParams with both nonzero rate and rate_meaning = RateMeaning.Indeterminate. 
              The meaning of rate must be known in order to have a nonzero rate field.")
    end
    return new{promote_type(typeof.((args[1],args[2],args[3]))...)}(promote_values(args[1:3]...)..., args[4:end]...)
  end
end

PROPS(::Type{RFParams}) = OrderedDict{String,String}(
  "rf_frequency"   => "Frequency of the oscillating electromagnetic field [Hz]",
  "harmon"         => "Harmonic number of the oscillating electromagnetic field w.r.t. the length of the 
                        entire containing `Beamline` [1]",
  "phi0"           => "Phase offset of the oscillating field w.r.t. `zero_phase` [rad]",
  "zero_phase"     => "A `PhaseRef` that specifies what `phi0` should mean, see `PhaseRef`",
  "traveling_wave" => "`true` if traveling wave, `false` if standing wave",
  "is_crabcavity"  => "`true` if this is a crab cavity, `false` otherwise"
)

"""
    RFParams

Defines parameters generally associated with radiofrequency (RF) cavities. The frequency 
of the oscillating electromagnetic field may be optionally specified using the property 
`rf_frequency` or `harmon`; whichever of these is *set* last will be the independent 
variable.

## Properties
$(PROPSDOC(RFParams))
"""
RFParams

# Default kwarg ctors
# This instead of @kwdef to allow 
# harmon_master kwarg
function RFParams(; 
  rate = Float32(0.0), 
  voltage = Float32(0.0), 
  phi0 = Float32(0.0), 
  rate_meaning = RateMeaning.Indeterminate, 
  zero_phase = PhaseRef.Accelerating, 
  traveling_wave = false, 
  is_crabcavity = false,
  harmon_master::Union{Nothing,Bool} = nothing,
)
  if !isnothing(harmon_master)
    if rate_meaning != RateMeaning.Indeterminate
      error("You specified both a rate_meaning and harmon_master. Please specify only one of these.")
    end
    rate_meaning = harmon_master ? RateMeaning.Harmon : RateMeaning.RFFrequency
  end
  RFParams(rate, voltage, phi0, rate_meaning, zero_phase, traveling_wave, is_crabcavity)
end

function RFParams{T}(; 
  rate = Float32(0.0), 
  voltage = Float32(0.0), 
  phi0 = Float32(0.0), 
  rate_meaning = RateMeaning.Indeterminate, 
  zero_phase = PhaseRef.Accelerating, 
  traveling_wave = false, 
  is_crabcavity = false,
  harmon_master::Union{Nothing,Bool} = nothing,
) where T
  if !isnothing(harmon_master)
    if rate_meaning != RateMeaning.Indeterminate
      error("You specified both a rate_meaning and harmon_master. Please specify only one of these.")
    end
    rate_meaning = harmon_master ? RateMeaning.Harmon : RateMeaning.RFFrequency
  end
  RFParams{T}(rate, voltage, phi0, rate_meaning, zero_phase, traveling_wave, is_crabcavity)
end

Base.eltype(::RFParams{T}) where {T} = T
Base.eltype(::Type{RFParams{T}}) where {T} = T

function Base.isapprox(a::RFParams, b::RFParams) 
  return  a.rate           ≈  b.rate && 
          a.voltage        ≈  b.voltage && 
          a.phi0           ≈  b.phi0 &&
          a.rate_meaning   == b.rate_meaning &&
          a.zero_phase     == b.zero_phase &&
          a.traveling_wave == b.traveling_wave &&
          a.is_crabcavity  == b.is_crabcavity
end

# Error if writes to rate while rate_meaning is Indeterminate:
function Base.setproperty!(rfp::RFParams{T}, key::Symbol, value) where {T}
  if key == :harmon_master
    error("RFParams property harmon_master is get-only at the RFParams level. Try setting it at the LatElement level.")
  elseif key == :rate && rfp.rate_meaning == RateMeaning.Indeterminate
    error("Cannot set rate of RFParams with rate_meaning = RateMeaning.Indeterminate")
  elseif key in (:rate, :voltage, :phi0)
    setfield!(rfp, key, T(last(promote_values(getfield(rfp, key), value))))
  else
    setfield!(rfp, key, value)
  end
  return value
end

function Base.getproperty(rfp::RFParams, key::Symbol)
  if key == :harmon_master
    if rfp.rate_meaning == RateMeaning.Indeterminate
      error("Unable to get key harmon_master from RFParams: rate_meaning = RateMeaning.Indeterminate")
    end
    return Bool(rfp.rate_meaning)
  else
    return getfield(rfp, key)
  end
end

function rawget(rfp::RFParams, key::Symbol)
  if key in (:harmon, :rf_frequency)
    rate_meaning = getfield(rfp, :rate_meaning)
    if rate_meaning == RateMeaning.Indeterminate
      return 0f0 # Default
    end
    stored = rate_meaning == RateMeaning.Harmon ? :harmon : :rf_frequency
    key == stored || error(lazy"Unable to rawget $key: $key is a dependent variable, computed from the independent variable $stored. Use rawget with :$stored instead")
    return getfield(rfp, :rate)
  end
  return invoke(rawget, Tuple{AbstractParams,Symbol}, rfp, key)
end

# Note that if rate = 0, rf_frequency = harmon = 0. So in 
# Note that in the case where voltage != 0 but rate = 0
isactive(rfp::RFParams) = (rfp.voltage != 0)

function Base.show(io::IO, a::RFParams)
  fields = fieldnames(RFParams)
  width = length("traveling_wave")
  println(io, nameof(typeof(a)))
  if a.rate_meaning == RateMeaning.RFFrequency
    println(io, " ", rpad("rf_frequency", width), " = ", param_repr(a.rate))
  elseif a.rate_meaning == RateMeaning.Harmon
    println(io, " ", rpad("harmon", width), " = ", param_repr(a.rate))
  end
  for field in fields
    if field == :rate || field == :rate_meaning
      continue
    end
    println(io, " ", rpad(String(field), width), " = ", param_repr(getproperty(a, field)))
  end
  return
end
