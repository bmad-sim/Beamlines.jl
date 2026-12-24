"""
    withvalues(f, c::Context; name=value, ...)
    withvalues(f, obj => (; name=value, ...), ...)

Calls `f()` with the variables of the `Context` `c`, or the properties of the objects (each a
`LatElement`, `Context`, `Controller`, `Beamline`, `Branch` or `Lattice`), set to the given values, and
returns what `f` returns. Thread-safe (see below).

The values are private: only `f` sees them, and the tasks that it starts. All others go on to see the
objects as they are, so that several tasks can use one lattice with different values at the same time.
The objects themselves are never changed, also if `f` throws.

This holds for everything set in `f` (`qf.Kn1 = 0.4`, `ring.context.k = 1`, `push!(c; ...)`, a
`Controller`, ...): it is gone when `withvalues` returns, except in objects that were made in `f`. Not
private are changes of anything else (e.g. global variables), and changes in place of a parameter group
that was gotten from an element (`qf.UniversalParams.L = 1`; use `qf.L = 1`). An object that is sent to
another process in `f` has the shared values there.

# Thread safety
`withvalues` is thread-safe: any number of tasks can call it at the same time, also for the same objects, each with
its own values, while others read the objects. No locks are needed for this. As everywhere in Julia, it is not safe
- to set an object outside of any `withvalues` (`qf.Kn1 = 0.4`, which changes the shared object) while other tasks use it;
- to set the same object in several tasks started in one `f`, as they share the values of that `withvalues`. (This
  includes elements that inherit from the same one, e.g. those of `qf` in a `Beamline`.) Call `withvalues` in each task
  instead, as in the last example.

On Julia 1.10, a task started in `f` does not see the values if `with_logger` is used around or in it: call
`withvalues` in the task too.

## Examples
```jldoctest
julia> qf = Quadrupole(Kn1=0.36, L=0.5);

julia> qd = Quadrupole(Kn1=DefExpr(() -> -qf.Kn1), L=0.5);

julia> withvalues(qf => (; Kn1=0.4)) do
         (qf.Kn1, qd.Kn1)
       end
(0.4, -0.4)

julia> (qf.Kn1, qd.Kn1)
(0.36, -0.36)
```
```julia
Threads.@threads for i in 1:8
  withvalues(ring.context; vrf = 1e6*i) do
    q3[i] = twiss(ring).q3 # each with its own vrf
  end
end
```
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
