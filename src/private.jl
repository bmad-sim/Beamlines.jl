# Private values: what withvalues sets is only seen by the task that calls it, and by the tasks it starts.
#
# An element, Context, ... is the same object for all tasks. What it holds is read and written only through
# _pdict, _seen and _mine!, which look first whether the current task has a private copy of it. So the same
# `qf.Kn1` gives a task its own value, also in a DefExpr or function that captured qf. A copy is made when
# something is set (_mine!), only of the object that is set: all others are read from the shared ones.

# Each withvalues has a Mark, which the objects made in it store (born). It does not know the PrivateValues, so that these can be
# freed while such an object exists. (mutable: each is === only to itself)
mutable struct Mark
  const parent::Union{Nothing,Mark}
end

mutable struct PrivateValues
  const mark::Mark # (its parent: that of the withvalues around this one)
  const parent::Union{Nothing,PrivateValues} # of the withvalues around this one
  # original => private copy. Never changed but replaced by a larger one, so that it is read without a lock
  @atomic copies::IdDict{Any,Any}
  @atomic elements::Bool # whether there are any of elements (else a tracking does not look for each one)
  const lock::ReentrantLock
end
PrivateValues(parent) = PrivateValues(Mark(isnothing(parent) ? nothing : parent.mark), parent, IdDict{Any,Any}(), false, ReentrantLock())
Base.deepcopy_internal(m::Mark, ::IdDict) = m

const PRIVATE = ScopedValue{Union{Nothing,PrivateValues}}(nothing)

# _private(): the private values of the current task, or nothing. _with_private(f, p): f() with p
@static if VERSION >= v"1.11"
  @inline _private() = PRIVATE[]
  _with_private(f, p) = with(f, PRIVATE => p)
else
  # with_logger drops the scoped values on Julia 1.10: kept in the task too (which its subtasks do not inherit)
  # (PRIVATE_USED: whether there was a withvalues yet, as these lookups take longer than the read itself)
  const PRIVATE_USED = Threads.Atomic{Bool}(false)
  @inline _private() = PRIVATE_USED[] ? _find_private() : nothing
  @noinline function _find_private()
    s = current_task().storage
    p = isnothing(s) ? nothing : get(s::IdDict{Any,Any}, :beamlines_private, nothing)
    return (isnothing(p) ? PRIVATE[] : p)::Union{Nothing,PrivateValues}
  end
  function _with_private(f, p)
    PRIVATE_USED[] = true
    return with(() -> task_local_storage(f, :beamlines_private, p), PRIVATE => p)
  end
end

# Whether an object was made in the withvalues p, or in one in it (born: the Mark of the one, nothing: outside of any).
# Changes to it in p are not private, so that it keeps them afterwards
function _made_in(born, p)
  while !isnothing(born)
    born === p.mark && return true
    born = born.parent
  end
  return false
end

# born of an object that is made now
_mark() = (p = _private(); isnothing(p) ? nothing : p.mark)

# What the current task sees of x, which the object key holds: its private copy, that of a withvalues around,
# or x itself. born: see _made_in. T: the type of what the object can hold
@inline function _seen(x, key, born, T=typeof(x))
  p = _private()
  return isnothing(p) ? x : _seen(p, x, key, born, T)
end
@noinline function _seen(p::PrivateValues, x, key, born, ::Type{T}) where {T}
  while !isnothing(p)
    _made_in(born, p) && return x
    if key isa Dict ? @atomic(p.elements) : true # (the key of the ParamDict of an element is its Dict)
      y = get(@atomic(p.copies), key, nothing)
      isnothing(y) || return y::T
    end
    p = p.parent
  end
  return x
end

# As _seen, to change it: in a withvalues a private copy, made at the first change
@inline function _mine!(x, key, born)
  p = _private()
  return isnothing(p) || _made_in(born, p) ? x : _mine!(p, x, key, born)
end
@noinline function _mine!(p::PrivateValues, x::T, key, born) where {T}
  y = get(@atomic(p.copies), key, nothing)
  isnothing(y) || return y::T
  return lock(p.lock) do # (another subtask may have made it meanwhile)
    z = get(@atomic(p.copies), key, nothing)
    isnothing(z) ? _set_private!(p, key, _private_copy(_seen(p, x, key, born, T))) : z
  end::T
end
# The copy of a value in an object: vectors may be changed in place, others are replaced
_copy_value(x) = x
_copy_value(x::AbstractArray) = Base.unaliascopy(x) # (of the same type, else an error)

_set_private!(p::PrivateValues, key, y) = lock(p.lock) do
  copies = copy(@atomic(p.copies))
  copies[key] = y
  @atomic p.copies = copies
  key isa Dict && @atomic p.elements = true
  y
end
