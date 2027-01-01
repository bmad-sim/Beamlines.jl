"""
    scalarize(t)

Value of `t` with derivative parts removed: ForwardDiff `Dual`s
and ReverseDiff tracked values are unwrapped at every nesting
level, and a TPS gives its scalar part. Arrays are processed
elementwise and parameter groups fieldwise; any other value is
returned unchanged.
"""
scalarize(t) = scalarize(TI.is_tps(t), t)
scalarize(::TI.IsNotTPS, t) = t
scalarize(::TI.IsTPS, t) = TI.scalar(t)
scalarize(t::AbstractArray) = scalarize.(t)

# See element.jl for scalarize function acting on parameter groups

"""
    scalarize!(ele::LatElement)

Modifies the `LatElement` so all element-level parameters are regular number types. 
This may be needed after optimizing the element's parameters using e.g. `ForwardDiff`, 
`ReverseDiff`, or `GTPSA`, which will set the parameter equal to a special number type 
that propagates the gradients.
"""
function scalarize!(ele::LatElement)
  pdict = _pdict!(ele)
  for (key, p) in pdict
    if key == InheritParams
      scalarize!(p.parent)
    elseif key != BeamlineParams
      setindex!(pdict, scalarize(p), key)
    end
  end
  return ele
end

"""
    scalarize!(bl::Beamline)

Modifies the `Beamline` and its `LatElement`s so all parameters are regular number types. 
This may be needed after optimizing the element's parameters using e.g. `ForwardDiff`, 
`ReverseDiff`, or `GTPSA`, which will set the parameter equal to a special number type 
that propagates the gradients.
"""
function scalarize!(bl::Beamline)
  for ele in bl.line
    scalarize!(ele)
  end
  dict = getfield(_mine!(bl.context), :d)
  for (k,v) in dict
    dict[k] = scalarize(v)
  end
  return bl 
end

"""
    scalarize!(branch::Branch)

Modifies all `Beamline`s and their `LatElement`s in the `Branch` so all parameters are 
regular number types. This may be needed after optimizing the element's parameters using 
e.g. `ForwardDiff`, `ReverseDiff`, or `GTPSA`, which will set the parameter equal to a 
special number type that propagates the gradients.
"""
function scalarize!(branch::Branch)
  for bl in branch.beamlines
    scalarize!(bl)
  end
  return branch
end