abstract type AbstractParams end

# The values of a parameter group have one type. If that is a TPS, the type may not tell its TPSA (e.g. GTPSA with a dynamic
# Descriptor): a number takes that of the TPS next to it, and TPSs of different TPSAs are an error, as if the type told.
# promote_values(xs...): xs, with the numbers next to a TPS as TPSs
promote_values(xs...) = (T = promote_type(map(typeof, xs)...); as_tps(TI.is_tps(T), T, xs))
as_tps(::TI.IsNotTPS, ::Type, xs) = xs
as_tps(::TI.IsTPS, ::Type{T}, xs) where {T} = (t = first_tps(xs...); map(x -> next_to(T, t, x), xs))
first_tps(x, xs...) = TI.is_tps(x) isa TI.IsTPS ? x : first_tps(xs...)
next_to(::Type{T}, t, x) where {T} = next_to(TI.is_tps(x), T, t, x)
next_to(::TI.IsNotTPS, ::Type{T}, t, x) where {T} = convert(T, zero(t) + x)
next_to(::TI.IsTPS, ::Type{T}, t, x) where {T} = TI.getinit(x) == TI.getinit(t) ? convert(T, x) :
  error("The values of a parameter group cannot be TPSs with different definitions of the TPSA")

# The same for the vectors of a group of multipoles, which get one element type
function promote_vectors(vs...)
  T = promote_type(map(eltype, vs)...)
  # Evaluated DefExprs can give a TPS of one order next to a number of another: the eltype is then only their common
  # supertype (Real), and the values tell that there is a TPS
  if !isconcretetype(T) && any(v -> any(x -> TI.is_tps(x) isa TI.IsTPS, v), vs)
    T = mapreduce(v -> mapreduce(typeof, promote_type, v), promote_type, vs)
  end
  return as_vectors(TI.is_tps(T), T, vs)
end
as_vectors(::TI.IsNotTPS, ::Type{T}, vs) where {T} = map(v -> convert(Vector{T}, v), vs)
function as_vectors(::TI.IsTPS, ::Type{T}, vs) where {T}
  all(isempty, vs) && return map(_ -> T[], vs)
  t = first(x for v in vs for x in v if TI.is_tps(x) isa TI.IsTPS)
  return map(v -> T[next_to(T, t, x) for x in v], vs)
end

# The same for a group of multipoles b and values that will be stored in it: (b, xs...)
function promote_values(b::AbstractParams, xs...)
  T = promote_type(eltype(b), map(typeof, xs)...)
  T === eltype(b) || (b = with_eltype(T, b, xs...))
  return (b, (TI.is_tps(T) isa TI.IsTPS ? Base.tail(promote_values(first(b.n), xs...)) : xs)...)
end

function Base.setproperty!(p::AbstractParams, key::Symbol, value)
  if TI.is_tps(fieldtype(typeof(p), key)) isa TI.IsTPS
    value = last(promote_values(getfield(p, key), value))
  end
  return invoke(setproperty!, Tuple{Any,Symbol,Any}, p, key, value)
end

"""
    isactive(p) -> Bool

Returns `true` if the parameter group `p` should be used in tracking. `isactive(nothing)`
is always `false`. By default a parameter group is active, however some parameter groups
define their own criteria, e.g. `RFParams` is only active if `voltage != 0`.

The `isactive` function does not check the `ignore_params` list.
"""
isactive(::AbstractParams) = true
isactive(::Nothing) = false

"""
    rawget(p::AbstractParams, key::Symbol)
    rawget(ele::LatElement, key::Symbol)

Gets the independent variable `key` of the parameter group `p` or of the element `ele` exactly
as it is stored, without evaluating deferred expressions: e.g. a `DefExpr` set for `Kn1` is
returned as that `DefExpr`. Evaluating it with `deval` in the `Context` of the element's
`Beamline` gives `getproperty(ele, key)`.

Properties which are not independent variables but computed from them (e.g. `Kn1L` or `Bn1`
when `Kn1` was set last, `E_ref` when `p_over_q_ref` was set, `s`) cannot be gotten raw, and
give an error.

## Examples
```jldoctest
julia> qf = Quadrupole(Kn1=DefExpr(c -> c.kq), L=0.5);

julia> bl = Beamline([qf], context=Context(kq=0.36));

julia> d = rawget(qf, :Kn1);

julia> qf.Kn1 = 2*d; # Twice the stored expression, still dependent on kq

julia> bl.context.kq = 0.4;

julia> bl[qf].Kn1
0.8
```
"""
function rawget(p::AbstractParams, key::Symbol)
  hasfield(typeof(p), key) || error(lazy"Unable to rawget $key: $key is not an independent variable stored in $(nameof(typeof(p)))")
  return getfield(p, key)
end

@generated function deval(a::AbstractParams, c::Context=DEFAULT_CONTEXT)
  apply = [
    begin
      # This is so deval never allocates another array unless is a DefExpr to deval
      if type <: AbstractArray && (eltype(type) <: DefExpr || isabstracttype(eltype(type)))
        :(deval.(getproperty(a, $(QuoteNode(name))), (c,)))
      else
        :(deval(getproperty(a, $(QuoteNode(name))), c))
      end 
    end for (type,name) in zip(fieldtypes(a),fieldnames(a))
  ]
  base_type = Base.typename(a).wrapper
  # Arrays of DefExprs (or of abstract type) are always evaluated, which also narrows their eltype
  if any(type <: AbstractArray && (eltype(type) <: DefExpr || isabstracttype(eltype(type))) for type in fieldtypes(a))
    return quote
      ($base_type)($(apply...))
    end
  end
  # Otherwise, if no field is a DefExpr, there is nothing to evaluate
  checks = [:(getfield(a, $(QuoteNode(name))) isa DefExpr) for (type,name) in zip(fieldtypes(a),fieldnames(a))
              if typeintersect(type, DefExpr) !== Union{}]
  return quote
    $(foldr((x, y) -> :($x || $y), checks; init=false)) || return a
    ($base_type)($(apply...))
  end
end

@generated function scalarize(a::AbstractParams)
  # scalarize may allocate array if override is provided that broadcasts
  # ReverseDiff has a type TrackArray so we do have to treat it separately
  # rather than acting on each element
  apply = [:(scalarize(getproperty(a, $(QuoteNode(name))))) for name in fieldnames(a)]
  base_type = Base.typename(a).wrapper
  return quote
    ($base_type)($(apply...))
  end
end

# Default parameter group show:
function Base.show(io::IO, a::AbstractParams)
  fields = fieldnames(typeof(a))
  width = maximum(length, String.(fields))
  println(io, nameof(typeof(a)))
  for field in fields
    println(io, " ", rpad(String(field), width), " = ", param_repr(getproperty(a, field)))
  end
  return
end

# By making the key the AbstractParams type name, we always have a consistent internal definition
# A wrapper of a Dict, not an alias: setindex! methods for a Dict type would invalidate compiled
# code of other packages that sets Dicts of abstract types
struct ParamDict <: AbstractDict{Type{<:AbstractParams}, AbstractParams}
  dict::Dict{Type{<:AbstractParams}, AbstractParams}
  born::Union{Nothing,Mark} # (see private.jl)
  ParamDict() = new(Dict{Type{<:AbstractParams}, AbstractParams}(), _mark())
end

# A copy whose parameter groups can be changed: also the vectors in them (e.g. the multipole strengths)
function _private_copy(h::ParamDict)
  c = copy(h)
  for (k, p) in h
    c.dict[k] = _private_copy(p)
  end
  return c
end
@generated _private_copy(p::AbstractParams) =
  Expr(:new, p, (:(_copy_value(getfield(p, $i))) for i in 1:fieldcount(p))...)

function ParamDict(kv) # from pairs (a Dict, a generator, ...), with the checks of setindex!
  h = ParamDict()
  for (k, v) in kv
    h[k] = v
  end
  return h
end
ParamDict(ps::Pair...) = ParamDict(ps)

Base.length(h::ParamDict) = length(h.dict)
Base.iterate(h::ParamDict) = iterate(h.dict)
Base.iterate(h::ParamDict, i) = iterate(h.dict, i)
Base.haskey(h::ParamDict, key) = haskey(h.dict, key)
Base.getindex(h::ParamDict, key) = h.dict[key]
Base.get(h::ParamDict, key, default) = get(h.dict, key, default)
Base.get(f::Base.Callable, h::ParamDict, key) = get(f, h.dict, key)
Base.delete!(h::ParamDict, key) = (delete!(h.dict, key); h)
Base.pop!(h::ParamDict, key) = pop!(h.dict, key)
Base.pop!(h::ParamDict, key, default) = pop!(h.dict, key, default)
Base.empty!(h::ParamDict) = (empty!(h.dict); h)
Base.empty(h::ParamDict) = ParamDict()
Base.copy(h::ParamDict) = (c = ParamDict(); merge!(c.dict, h.dict); c)

Base.setindex!(h::ParamDict, v, key) = error("Incorrect key/value types for ParamDict")
Base.setindex!(h::ParamDict, v, key::Type{<:AbstractParams}) = error(lazy"Incorrect value for $key: !($v isa $key)")

function Base.setindex!(h::ParamDict, v::AbstractParams, key::Type{<:AbstractParams})
  # 208 ns and 3 allocations to check that we set correctly
  # Parameter groups rarely added so perfectly fine
  typeof(v) <: key || error(lazy"Key type $key does not match parameter group type $(typeof(v))")
  h.dict[key] = v
  return h
end