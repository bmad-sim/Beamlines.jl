abstract type _AbstractBeamline end # Only subtype is Beamline
abstract type _AbstractBranch end   # Only subtype is Branch

#---------------------------------------------------------------------------------------------------

# The Context that a Beamline, Branch or Lattice x stores, as the current task sees it (see private.jl)
@inline _own_context(x) = _seen(getfield(x, :context), x, getfield(x, :born), Context)::Context
function _own_context!(x, c::Context)
  p = _private()
  isnothing(p) || _made_in(getfield(x, :born), p) ? setfield!(x, :context, c) : _set_private!(p, x, c)
  return c
end

mutable struct _Lattice{B<:_AbstractBranch}
  name::String
  branches::ReadOnlyVector{B,Vector{B}}
  context::Context 
  born::Union{Nothing,Mark} # (see private.jl)
  function _Lattice{B}(branches::Vector{B}; name::String = "", context=Context(), 
                       _adopt::Bool = false) where {B<:_AbstractBranch}
    # The Lattice holds copies of the Branches (see `copy(::Branch)`), so the Branches passed 
    # in are not modified and the same Branch may appear more than once. `_adopt` is internal: 
    # it says the Branches were just constructed and are referenced nowhere else, so they are 
    # used as-is. A copy has the same Context contents as the Branch it was made from, so the 
    # Context merged below is the same either way.
    branches = _adopt ? branches : B[copy(br) for br in branches]

    lattice = new(name, ReadOnlyVector(branches), context, _mark())
    for (i, br) in enumerate(branches)
      context = merge(br.context, context)
      setfield!(br, :lattice, lattice)
      setfield!(br, :lattice_index, i)
      setfield!(br, :context, NULL_CONTEXT) # The Context is stored only in the Lattice
      if br.name == ""; br.name = "b$i"; end
    end

    setfield!(lattice, :context, context)
    return lattice
  end
end

#---------------------------------------------------------------------------------------------------

"""
    mutable struct _Branch{T<:_AbstractBeamline} <: _AbstractBranch

`_Branch` exists to break a mutual type recursion since
`Beamline` has a reference to a `Branch`, and `Branch` needs a vector of `Beamline`s. 
Julia < v1.14 has no forward declarations, so to get around this, `_Branch` is used.

Why not just use `Branch{T}` and skip defining `_Branch`?
This could be done but in this case `Branch` would become a `UnionAll` rather than a concrete type
leading to type instability.
"""
mutable struct _Branch{T<:_AbstractBeamline} <: _AbstractBranch
  name::String
  const beamlines::ReadOnlyVector{T,Vector{T}}
  lattice::_Lattice{_Branch{T}} # This should be HARD to change, not allowed easily
  lattice_index::Int            # This should be HARD to change, not allowed easily
  context::Context 
  born::Union{Nothing,Mark} # (see private.jl)
  function _Branch{T}(beamlines::Vector{T}; name::String = "", context=Context(), 
                      _adopt::Bool = false) where {T<:_AbstractBeamline}
    # The Branch holds copies of the Beamlines (see `copy(::Beamline)`), so the Beamlines passed 
    # in are not modified and the same Beamline may appear more than once. `_adopt` is internal: 
    # it says the Beamlines were just constructed and are referenced nowhere else, so they are 
    # used as-is. A copy has the same Context contents as the Beamline it was made from, so the 
    # Context merged below is the same either way.
    beamlines = _adopt ? beamlines : T[copy(bl) for bl in beamlines]

    branch = new(name, ReadOnlyVector(beamlines), NULL_LATTICE, -1, context, _mark())
    for (i, bl) in enumerate(beamlines)
      context = merge(bl.context, context)
      setfield!(bl, :branch, branch)
      setfield!(bl, :branch_index, i)
      setfield!(bl, :context, NULL_CONTEXT) # The Context is stored only in the Branch
    end

    setfield!(branch, :context, context)
    return branch
  end
end

#---------------------------------------------------------------------------------------------------

@enumx RefMeaning p_over_q_ref E_ref pc_ref dp_over_q_ref dE_ref dpc_ref

@inline function refmeaning_to_sym(ref_meaning::RefMeaning.T)
  if ref_meaning == RefMeaning.p_over_q_ref
    return :p_over_q_ref
  elseif ref_meaning == RefMeaning.E_ref
    return :E_ref
  elseif ref_meaning == RefMeaning.pc_ref
    return :pc_ref
  elseif ref_meaning == RefMeaning.dp_over_q_ref
    return :dp_over_q_ref
  elseif ref_meaning == RefMeaning.dE_ref
    return :dE_ref
  else
    return :dpc_ref
  end
end

@inline function sym_to_refmeaning(sym::Symbol)
  if sym == :p_over_q_ref
    return RefMeaning.p_over_q_ref
  elseif sym == :E_ref
    return RefMeaning.E_ref
  elseif sym == :pc_ref
    return RefMeaning.pc_ref
  elseif sym == :dp_over_q_ref
    return RefMeaning.dp_over_q_ref
  elseif sym == :dE_ref
    return RefMeaning.dE_ref
  else
    return RefMeaning.dpc_ref
  end
end

#---------------------------------------------------------------------------------------------------

mutable struct Beamline <: _AbstractBeamline
  const line::ReadOnlyVector{LatElement, Vector{LatElement}}
  branch::_Branch{Beamline} # This should be HARD to change, not allowed easily
  branch_index::Int         # This should be HARD to change, not allowed easily
  context::Context 
  born::Union{Nothing,Mark} # (see private.jl)
  @doc"""
      Beamline(line; kwargs...)

  Constructs a `Beamline` out of the `LatElement`s in the vector `line`. The `LatElement`s 
  in the `Beamline` will be automatically constructed as children of those `LatElement`s in 
  `line`, inheriting all of their properties. 

  The reference energy of the beamline may be optionally specified using one of the keyword 
  arguments: `E_ref`, `pc_ref`, `p_over_q_ref`, `dE_ref`, `dpc_ref`, or `dp_over_q_ref`.
  Whichever of these is specified will be the independent variable. The species of 
  the beamline may be optionally specified using the `species_ref` keyword argument.
  Specifying either of these keyword arguments will permanently override both the reference 
  species and energy defined in the first `LatElement` -- see the warning below.

  ## Examples
  ```julia
  qf = Quadrupole(Kn1=0.36, L=0.5)
  d = Drift(L=1)
  qd = Quadrupole(Kn1=-0.36, L=0.5)

  fodo = Beamline([qf, d, qd, d], species_ref=Species("electron"), E_ref=18e9)
  ```

  Alternatively, one can specify the reference species/energy in the first element:

  ```julia
  qf = Quadrupole(Kn1=0.36, L=0.5, species_ref=Species("electron"), E_ref=18e9)
  d = Drift(L=1)
  qd = Quadrupole(Kn1=-0.36, L=0.5)

  fodo = Beamline([qf, d, qd, d])
  ```

  ## Keyword arguments
  - `context`: A `Context` struct containing variables that can be stored in the beamline
      for convenience. If the `Beamline` is put in a `Branch`, this is merged into the
      `Context` shared by the whole `Branch` -- see `Branch`.
  - `species_ref`: Reference species of the beamline. 
  - `E_ref`: Total reference energy [eV]
  - `pc_ref`: Reference momentum [eV/c]
  - `p_over_q_ref`: A *signed* reference magnetic rigidity [T * m]
  - `dE_ref`: Change in total reference energy w.r.t. the directly-upstream beamline in 
      units [eV]
  - `dpc_ref`: Change in reference momentum w.r.t. the directly-upstream beamline in 
      units [eV/c]
  - `dp_over_q_ref`: Change in *signed* reference magnetic rigidty w.r.t. the directly 
      upstream beamline [T * m]

  !!! warning
      Keyword arguments specified to the `Beamline` constructor will permanently override any 
      corresponding properties specified in the first `LatElement` of the beamline. E.g., 
      ```julia
      beg = Marker(species_ref=Species("electron"), E_ref=18e9)

      a = Beamline([beg])
      b = Beamline([beg], species_ref=Species("proton"), E_ref=1e9)

      a.E_ref == beg.E_ref == 18e9 # true
      b.E_ref == 1e9               # true
      b.E_ref != beg.E_ref         # true

      # If `beg` is reset:
      beg.species_ref = Species("positron")

      # `a` will still inherit it, but `b` will not:
      a.species_ref == beg.species_ref   # true
      b.species_ref == Species("proton") # true
      b.species_ref != beg.species_ref   # true
      ```
  """
  function Beamline(
    line;
    species_ref::Union{Species,DefExpr{Species}}=Species(),  
    p_over_q_ref=nothing, 
    E_ref=nothing, 
    pc_ref=nothing,
    dp_over_q_ref=nothing, 
    dE_ref=nothing, 
    dpc_ref=nothing,
    context=Context(),
  )
    kwargs = (p_over_q_ref, E_ref, pc_ref, dp_over_q_ref, dE_ref, dpc_ref)
    kwarg_syms = (:p_over_q_ref, :E_ref, :pc_ref, :dp_over_q_ref, :dE_ref, :dpc_ref)
    c = count(t->!isnothing(t), kwargs)
    if c > 1
      error(lazy"Only one of $(kwarg_syms) can be specified")
    end
    
    if (c == 1 || !isnullspecies(species_ref)) # set occurring at Beamline ctor
      if length(line) < 1
        error("At least one LatElement must be included in the Beamline to specify a reference species/energy.")
      end
    end

    # For Python sanity and linear-indexing guarantee
    line = convert(Vector{LatElement}, vec(line))

    bl = new(ReadOnlyVector(Vector{LatElement}(undef, length(line))), NULL_BRANCH, -1, context, _mark())

    for i in eachindex(bl.line)
      if i != 1 && haskey(_pdict(line[i]), InitialBeamlineParams)
        error(lazy"
          Cannot construct Beamline: element $i contains an InitialBeamlineParams 
          which can only be placed in the first element of a Beamline. To include 
          reference energy/species changes in the middle of an accelerator, use the 
          Branch constructor instead which will automatically construct separate 
          Beamlines for each InitialBeamlineParams.
        ")
      end
      bl.line.parent[i] = LatElement(ParamDict(InheritParams=>InheritParams(line[i])))
      getfield(bl.line[i], :pdict)[BeamlineParams] = BeamlineParams(bl, i)
    end

    if (c == 1 || !isnullspecies(species_ref)) # set occurring at Beamline ctor
      pdict1 = getfield(first(bl.line), :pdict)
      ibp = InitialBeamlineParams()
      pdict1[InitialBeamlineParams] = ibp # then override the parent
      # Initialize with values from parent if parent has it
      if haskey(pdict1, InheritParams)
        ppdict = _pdict((pdict1[InheritParams]::InheritParams).parent)
        if haskey(ppdict, InitialBeamlineParams)
          pibp = ppdict[InitialBeamlineParams]::InitialBeamlineParams
          setfield!(ibp, :ref_meaning, getfield(pibp, :ref_meaning))
          setfield!(ibp, :ref,         getfield(pibp, :ref))
          setfield!(ibp, :species_ref, getfield(pibp, :species_ref))
        end
      end
    end

    if c == 1 
      idx = findfirst(t->!isnothing(t), kwargs)
      sym = (:p_over_q_ref, :E_ref, :pc_ref, :dp_over_q_ref, :dE_ref, :dpc_ref)[idx]
      ref = (p_over_q_ref, E_ref, pc_ref, dp_over_q_ref, dE_ref, dpc_ref)[idx]
      setproperty!(first(bl.line), sym, ref)
    end

    if !isnullspecies(species_ref)
      setproperty!(first(bl.line), :species_ref, species_ref)
    end
    
    return bl
  end

  # Copy constructor used by `Base.copy`. Each element of the copy is a new `LatElement` that 
  # inherits from the corresponding element of `src` and has its own `BeamlineParams`.
  function Beamline(src::Beamline)
    bl = new(ReadOnlyVector(Vector{LatElement}(undef, length(src.line))), NULL_BRANCH, -1, 
             copy(src.context), _mark())
    for i in eachindex(bl.line)
      bl.line.parent[i] = LatElement(ParamDict(InheritParams=>InheritParams(src.line[i])))
      getfield(bl.line[i], :pdict)[BeamlineParams] = BeamlineParams(bl, i)
    end
    return bl
  end
end

#---------------------------------------------------------------------------------------------------

PROPS(::Type{Beamline}) = OrderedDict{String,String}(
  "line"         => "A read-only array of `LatElements` in the beamline, in order",
  "context"     => "`Context` struct containing control variables associated with the beamline. If in a `Branch`, this is shared by the whole `Branch` (and `Lattice`, if any), and setting it sets it for all of them",
  "branch"       => "`Branch` that the beamline is placed in, if any",
  "branch_index" => "Index of the beamline in the `Branch`, if in a `Branch`",
)

#---------------------------------------------------------------------------------------------------

"""
    Beamline

Structure containing a vector of `LatElement`s in an ordered sequence, and optionally 
a `Context` struct containing conrol variables associated with the beamline for 
convenience. The reference species (specified as `species_ref` and reference energy 
(specified as one of `E_ref`, `pc_ref`, `p_over_q_ref`, `dE_ref`, `dpc_ref`, or 
`dp_over_q_ref`) is uniform over the entire beamline. The most-recently specified of 
these reference energy quantites will be stored as the independent variable, in the 
first `LatElement` of the `Beamline`.

## Properties
$(PROPSDOC(Beamline))
""" Beamline

#---------------------------------------------------------------------------------------------------

"""
    empty!(::Beamline)

Removes `BeamlineParams` from all elements in the `Beamline` and empties 
the array of `LatElement`s.

WARNING: this is irreversible.
"""
function Base.empty!(bl::Beamline)
  for ele in bl.line
    delete!(getfield(ele, :pdict), BeamlineParams)
  end
  empty!(bl.line.parent)
  return bl
end

#show(io::IO, ::MIME"text/plain", bl::Beamline) = show(io, bl)

function Base.show(io::IO, bl::Beamline)
  println(io, "Beamline:")
  lines_used = 1
  name = :Inferred
  try 
    species_ref = bl.species_ref
    name = nameof(species_ref)
  catch
  end
  println(io, " species_ref", " = ", name)
  lines_used += 1
  ref = :Inferred 
  ref_meaning = refmeaning_to_sym(getfield(InitialBeamlineParams(), :ref_meaning)) # Default
  try
    ibp = first(bl.line).InitialBeamlineParams
    ref_meaning = refmeaning_to_sym(ibp.ref_meaning)
    ref = ibp.ref 
  catch
  end
  println(io, " "*String(ref_meaning), " = ", param_repr(ref))
  lines_used += 1

  branch_index = getfield(bl, :branch_index)
  if branch_index != -1
    println(io, " branch_index", " = ", branch_index)
    lines_used += 1
  end

  offset = 6

  N_ele = length(bl.line)
  # Index, Name, Kind, s
  ele_table = Matrix{Any}(nothing, 1+N_ele, 6)
  ele_table[1,:] = ["Index", "Name", "Kind", "L [m]", "s [m]", "s_downstream [m]"]

  for i in 1:N_ele
    ele = bl.line[i]
    ele_table[i+1,:] = [ele.beamline_index, ele.name, ele.kind, param_repr(ele.L), param_repr(ele.s), param_repr(ele.s+ele.L)]
    lines_used += 1
    if get(io, :limit, false) && lines_used > displaysize(io)[1]-offset
      break
    end
  end

  println(io)
  pretty_table(io, ele_table;
    limit_printing=get(io, :limit, false),
    alignment=:l,
    show_column_labels=false,
    fit_table_in_display_horizontally=get(io, :limit, false),
    fit_table_in_display_vertically=get(io, :limit, false),
    table_format = TextTableFormat(
      borders = text_table_borders__borderless,
      horizontal_line_at_beginning=false,
    ),
    display_size=(displaysize(io)[1]-offset, displaysize(io)[2]),
    highlighters=[TextHighlighter((v,i,j)->i == 1, crayon"bold")],
    new_line_at_end=false,
    formatters=[(v, i, j)-> isnothing(v) ? "" : v]
  )
  return
end

#---------------------------------------------------------------------------------------------------

"""
    Base.copy(bl::Beamline)

Copy of `bl` that is not in any `Branch` and has a copy of the `Context` of `bl`. Each 
`LatElement` of the copy is a new element that inherits (via `InheritParams`) from the 
corresponding element of `bl` and has its own `BeamlineParams`. Parameters are therefore shared 
with `bl` through inheritance, while the position of each element (`s`, `beamline`, etc.) is 
that in the copy. `bl` is not modified.
"""
Base.copy(bl::Beamline) = Beamline(bl)

#---------------------------------------------------------------------------------------------------

Base.propertynames(::Beamline) = (:line, :branch, :branch_index, :context, :p_over_q_ref, :E_ref, :pc_ref, :dp_over_q_ref, :dE_ref, :dpc_ref, :species_ref)

function Base.getproperty(b::Beamline, key::Symbol)
  # Fields first, so that inference knows their types (trygetproperty does not constant-fold)
  key === :line && return getfield(b, :line)
  key === :context && return _context(b)
  prop = trygetproperty(b, key)
  if prop isa GetError
    error(prop.msg)
  end
  return prop
end

#---------------------------------------------------------------------------------------------------

"""
    _context(bl::Beamline)

Return the `Context` of `bl`: the `Context` stored in the `Lattice` or `Branch` that `bl` 
is in, if any, else the `Context` stored in `bl` itself. See `_context(::Branch)`.
"""
@inline function _context(bl::Beamline)
  if getfield(bl, :branch_index) == -1
    return _own_context(bl)
  else
    return _context(getfield(bl, :branch))
  end
end

function trygetproperty(b::Beamline, key::Symbol)
  # Fast gets first, hopefully constant prop
  if key == :context
    return _context(b)
  elseif key in (:line, :branch, :branch_index)
    # (the index tells: the NULL_BRANCH of a copy, e.g. of deepcopy or from a file, is another object)
    if key in (:branch, :branch_index) && getfield(b, :branch_index) == -1
      return GetError(lazy"Unable to get $key: Beamline is not in a Branch")
    else
      return getfield(b, key)
    end

  elseif key in (:E_ref, :pc_ref, :p_over_q_ref, :dE_ref, :dpc_ref, :dp_over_q_ref, :species_ref)
    if length(b.line) < 1
      branch_index = getfield(b, :branch_index)
      if branch_index == -1 || branch_index == 1
        return GetError(lazy"Unable to get $key: $key of the Beamline is not set nor inferrable")
      else
        return trygetproperty(getfield(b, :branch).beamlines[branch_index-1], key)
      end
    else
      return try_get_bl_params(first(b.line), key, _context(b))
    end

  else
    error(lazy"Unable to get property $key from Beamline: Beamline does not have this property")
  end
end

function Base.setproperty!(b::Beamline, key::Symbol, value)
  if key in (:line, :branch, :branch_index)
    error(lazy"Unable to set property $key: this field is protected")
  elseif key == :context
    if getfield(b, :branch_index) == -1
      _own_context!(b, value)
    else  # The Context is shared by the whole Branch (and Lattice, if any)
      setproperty!(getfield(b, :branch), key, value)
    end
  elseif key in (:E_ref, :pc_ref, :p_over_q_ref, :dE_ref, :dpc_ref, :dp_over_q_ref, :species_ref)
    if length(b.line) < 1
      error(lazy"Unable to set $key of Beamline with no elements")
    else
      return setproperty!(first(b.line), key, value)
    end
  else
    error(lazy"Unable to set property $key of Beamline: Beamline does not have this property")
  end
end

struct BeamlineParams <: AbstractParams
  beamline::Beamline
  beamline_index::Int
end

PROPS(::Type{BeamlineParams}) = OrderedDict{String,String}(
  "beamline"       => "`Beamline` that this `LatElement` is in",
  "beamline_index" => "Index of the `line` array of the `Beamline` that this element is at",
  "s"              => "Longitudinal position from the start of the `Beamline` at the entrance of the element [m]",
  "s_downstream"   => "Longitudinal position from the start of the `Beamline` at the exit of the element [m]",
  PROPS(Beamline)...,
)

"""
    BeamlineParams

Defines information for `LatElement`s that are in a `Beamline`.

## Properties
$(PROPSDOC(BeamlineParams))
"""
BeamlineParams

#---------------------------------------------------------------------------------------------------

function Base.show(io::IO, bp::BeamlineParams)
  println(io, typeof(bp))
  width = length(" beamline_index") # longest String
  println(io, rpad(" beamline_index", width), " = ", bp.beamline_index)
  println(io, rpad(" s",width), " = ", param_repr(bp.s))
  println(io, rpad(" s_downstream",width), " = ", param_repr(bp.s_downstream))

  branch_index = getfield(bp.beamline, :branch_index)
  if branch_index != -1
    println(io, rpad(" branch_index", width), " = ", branch_index)
  end

  return
end

# Make E_ref and p_over_q_ref (in beamline) be properties
# Also make s a property of BeamlineParams
# Note that because BeamlineParams is immutable, not setting rn
Base.propertynames(::BeamlineParams) = (:beamline, :beamline_index, :s, :s_downstream, :p_over_q_ref, :E_ref, :pc_ref, :dp_over_q_ref, :dE_ref, :dpc_ref, :species_ref, :branch, :branch_index)

function Base.setproperty!(bp::BeamlineParams, key::Symbol, value)
  # only settable at first element
  if key in (:p_over_q_ref, :E_ref, :pc_ref, :dp_over_q_ref, :dE_ref, :dpc_ref)
    if bp.beamline_index == 1 # && !any(t->haskey(getfield(t, :pdict), InheritParams) && getfield(t, :pdict)[InheritParams].parent === ele, bp.beamline.line)
      return setproperty!(bp.beamline, key, value)
    else
      error(lazy"
        Property $key is a Beamline property, and therefore is only settable at 
        at the first element in a Beamline Consider setting $key at the Beamline 
        level (e.g. beamline.$key = $value), or setting this parameter in an element 
        prior to Branch construction to automatically generate a separate Beamline.
      ")
    end
  else
    return setproperty!(bp.beamline, key, value)
  end
end

#---------------------------------------------------------------------------------------------------

function Base.getproperty(bp::BeamlineParams, key::Symbol)
  if key in (:p_over_q_ref, :E_ref, :pc_ref, :species_ref, :branch, :branch_index, :ref)
    return deval(getproperty(bp.beamline, key), _context(bp.beamline))
  elseif key in (:dp_over_q_ref, :dE_ref, :dpc_ref)
    if bp.beamline_index != 1
      return 0
    else
      return deval(getproperty(bp.beamline, key), _context(bp.beamline))
    end
  elseif key in (:s, :s_downstream)
    if key == :s
      n = bp.beamline_index - 1
    else
      n = bp.beamline_index
    end

    # s is the sum of the lengths of the preceding elements in the Beamline plus, if the Beamline
    # is in a Branch, s at the end of the nearest preceding non-empty Beamline.
    bl = bp.beamline
    s_in_bl = deval(sum(bl.line[i].L for i in 1:n; init=0.0f0), _context(bl))
    branch_idx = getfield(bl, :branch_index)
    if branch_idx > 1
      beamlines = getfield(bl, :branch).beamlines
      k = findlast(b -> !isempty(b.line), view(beamlines, 1:branch_idx-1))
      isnothing(k) || return beamlines[k].line[end].s_downstream + s_in_bl
    end
    return s_in_bl
  else
    return getfield(bp, key)
  end
end

@kwdef mutable struct InitialBeamlineParams <: AbstractParams
  species_ref::Species       = Species()
  ref_meaning::RefMeaning.T  = RefMeaning.p_over_q_ref
  ref                        = nothing
end


PROPS(::Type{InitialBeamlineParams}) = OrderedDict{String,String}(
  "species_ref"   => "Reference species of the beamline",
  "E_ref"         => "Total reference energy [eV]",
  "pc_ref"        => "Reference momentum [eV/c]",
  "p_over_q_ref"  => "A *signed* reference magnetic rigidity [T * m]",
  "dE_ref"        => "Change in total reference energy w.r.t. the directly-upstream beamline [eV]",
  "dpc_ref"       => "Change in reference momentum w.r.t. the directly-upstream beamline [eV/c]",
  "dp_over_q_ref" => "Change in *signed* reference magnetic rigidty w.r.t. the directly-upstream beamline [T * m]",
)

#---------------------------------------------------------------------------------------------------

"""
    InitialBeamlineParams

Defines the reference species and energy of the beamline. These parameters may be "set" in the 
first element of the beamline or at the `Beamline` level, and retrieved at any element in the 
beamline. If the reference species or energy is not set, then it will inherit that quantity from 
an upstream beamline if in a `Branch`.

## Properties
$(PROPSDOC(InitialBeamlineParams))
"""
InitialBeamlineParams

function Base.isapprox(a::InitialBeamlineParams, b::InitialBeamlineParams)
  return getfield(a, :ref) ≈ getfield(b, :ref) &&
          getfield(a, :ref_meaning) == getfield(b, :ref_meaning) &&
          getfield(a, :species_ref) == getfield(b, :species_ref) 
end

function Base.show(io::IO, ibp::InitialBeamlineParams)
  println(io, typeof(ibp))
  width = length(" species_ref") # longest String

  name = :Inferred
  try 
    species_ref = ibp.species_ref
    name = nameof(species_ref)
  catch
  end
  println(io, rpad(" species_ref", width), " = ", name)

  ref = :Inferred
  try
    ref = ibp.ref
  catch
  end
  ref_meaning = refmeaning_to_sym(ibp.ref_meaning)
  println(io, rpad((" "*String(ref_meaning)), width), " = ", param_repr(ref))
  return
end

#---------------------------------------------------------------------------------------------------

function Base.setproperty!(ibp::InitialBeamlineParams, key::Symbol, value)
  if key in (:E_ref, :p_over_q_ref, :pc_ref, :dE_ref, :dp_over_q_ref, :dpc_ref)
    setfield!(ibp, :ref_meaning, sym_to_refmeaning(key))
    setfield!(ibp, :ref, value)
  else
    setfield!(ibp, key, value)
  end
  return value
end

#---------------------------------------------------------------------------------------------------

function Base.getproperty(ibp::InitialBeamlineParams, key::Symbol)
  prop = trygetproperty(ibp, key)
  if prop isa GetError
    error(prop.msg)
  end
  return prop
end

function rawget(ibp::InitialBeamlineParams, key::Symbol)
  if key == :species_ref
    species_ref = getfield(ibp, :species_ref)
    isnullspecies(species_ref) && error("Unable to rawget species_ref: species_ref is not an independent variable of this Beamline (it may be inherited from an upstream Beamline)")
    return species_ref
  elseif key in (:E_ref, :pc_ref, :p_over_q_ref, :dE_ref, :dpc_ref, :dp_over_q_ref)
    stored = refmeaning_to_sym(getfield(ibp, :ref_meaning))
    if isnothing(getfield(ibp, :ref))
      error(lazy"Unable to rawget $key: $key is not an independent variable of this Beamline (it may be inherited from an upstream Beamline)")
    end
    key == stored || error(lazy"Unable to rawget $key: $key is a dependent variable, computed from the independent variable $stored. Use rawget with :$stored instead")
    return getfield(ibp, :ref)
  end
  return invoke(rawget, Tuple{AbstractParams,Symbol}, ibp, key)
end

#---------------------------------------------------------------------------------------------------

function trygetproperty(ibp::InitialBeamlineParams, key::Symbol)
  if key in (:ref, :species_ref, :ref_meaning)
    field = deval(getfield(ibp, key))
    if key == :ref && isnothing(field)
      return GetError("Unable to get ref: ref has not been set")
    elseif key == :species_ref && isnullspecies(field)
      return GetError("Unable to get species_ref: species_ref has not been set")
    end
    return field
  else
    ref_meaning = refmeaning_to_sym(getfield(ibp, :ref_meaning))
    if key == ref_meaning
      ref = trygetproperty(ibp, :ref)
      if ref isa GetError
        return GetError(lazy"Unable to get $key: $key has not be set.")
      end
      return ref
    elseif key in (:p_over_q_ref, :E_ref, :pc_ref) && ref_meaning in (:p_over_q_ref, :E_ref, :pc_ref)
      species_ref = trygetproperty(ibp, :species_ref)
      if species_ref isa GetError
        # Make it more informative:
        return GetError(lazy"
          Unable to get $key: stored is $ref_meaning and computing $key requires a species_ref,
          which has not been set.
        ")
      end
      ref = trygetproperty(ibp, :ref)
      if ref isa GetError
        return GetError(lazy"Unable to get $key: $ref_meaning has not be set.")
      end
      return ref_abs_convert(key, ref, ref_meaning, species_ref)
    else
      return GetError(lazy"
        Unable to get property $key: InitialBeamlineParams has stored $(ibp.ref_meaning), and
        so property $key depends on an upstream Branch which has not been constructed yet.
      ")
    end
  end
end

#---------------------------------------------------------------------------------------------------

function scalarize(a::InitialBeamlineParams)
  return InitialBeamlineParams(
    scalarize(getfield(a, :species_ref)),
    scalarize(getfield(a, :ref_meaning)),
    scalarize(getfield(a, :ref)),
  )
end
