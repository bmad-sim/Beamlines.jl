"""
    withvalues(f, object => (; name=value, ...), ...)
    withvalues(f, context::Context; name=value, ...)

Runs `f()` with some properties of a lattice set to other values, and returns what `f` returns. Only the code in `f` sees
these values. The lattice itself is not changed, so nothing has to be set back afterwards, also if `f` throws an error.

Each `object` can be a `LatElement`, `Context`, `Controller`, `Beamline`, `Branch` or `Lattice`.

# Examples
Try another strength of a quadrupole:
```jldoctest withvalues
julia> qf = Quadrupole(Kn1=0.36, L=0.5);

julia> withvalues(qf => (; Kn1=0.4)) do
         qf.Kn1
       end
0.4

julia> qf.Kn1
0.36
```
All that depends on the value follows, such as a deferred expression in another element:
```jldoctest withvalues
julia> qd = Quadrupole(Kn1=DefExpr(() -> -qf.Kn1), L=0.5);

julia> withvalues(qf => (; Kn1=0.4)) do
         qd.Kn1
       end
-0.4
```
The variables of a `Context` can be given as keyword arguments:
```jldoctest withvalues
julia> c = Context(k=0.3);

julia> withvalues(c; k=0.5) do
         c.k
       end
0.5
```
Values can also be set in the block itself. They are gone after it, too:
```jldoctest withvalues
julia> withvalues() do
         qf.Kn1 = 0.4
         c.k = 0.5
         (qf.Kn1, c.k)
       end
(0.4, 0.5)

julia> (qf.Kn1, c.k)
(0.36, 0.3)
```

# Several tasks at the same time
`withvalues` is thread-safe. Several tasks can use the same lattice at the same time, each with its own values:
```jldoctest withvalues
julia> tasks = [Threads.@spawn withvalues(() -> qf.Kn1, qf => (; Kn1=x)) for x in (0.4, 0.5)];

julia> fetch.(tasks)
2-element Vector{Float64}:
 0.4
 0.5
```
A task that is started in the block of a `withvalues` sees the values of this block.

Two things are not thread-safe:
- Setting a property outside of a `withvalues`, while other tasks use the lattice. This changes the lattice itself.
- Setting properties of the same element in several tasks that were started in the same block, as these tasks share
  one set of values. Let each task call `withvalues` instead, as above. (Elements of a `Beamline` that were made from
  the same element count as the same one, because they share its properties.)

# What stays after the block
- An object that is made in the block, e.g. a new `Quadrupole`, keeps all that was set on it there.
- Changes of anything that is not a lattice object, e.g. of a global variable or an array.
- Changes made in a parameter group directly: `qf.UniversalParams.L = 1` changes the lattice itself. Use `qf.L = 1`.

On Julia 1.10, a task that is started in the block does not see its values if `with_logger` is used in or around the
block. Call `withvalues` in the task, too.

How this works is described in "For Developers" in the documentation.
"""
withvalues(f, c::Context; values...) = withvalues(f, c => NamedTuple(values))
function withvalues(f, sets::Pair...)
  return _with_private(PrivateValues(_private())) do
    for (obj, values) in sets
      obj isa Union{LatElement,Context,Controller,Beamline,Branch,Lattice} ||
        error(lazy"withvalues sets the values of a LatElement, Context, Controller, Beamline, Branch or Lattice, not of a $(typeof(obj))")
      for (name, value) in pairs(values)
        setproperty!(obj, Symbol(name), value)
      end
    end
    f()
  end
end

# A deepcopy has the Context that the current task sees, and is an object made here (see private.jl)
for T in (:Beamline, :Branch, :Lattice)
@eval function Base.deepcopy_internal(x::$T, stackdict::IdDict)
  haskey(stackdict, x) && return stackdict[x]::$T
  y = invoke(Base.deepcopy_internal, Tuple{Any,IdDict}, x, stackdict)::$T
  setfield!(y, :context, Base.deepcopy_internal(_own_context(x), stackdict))
  setfield!(y, :born, _mark())
  return y
end
end
