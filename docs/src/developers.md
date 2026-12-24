
# For Developers

All properties stored in `Beamline`s and `LatElement`s must be independent variables. There is no bookkeeping. Dependent variables should then be get/set by overriding `getproperty` and `setproperty!`, as well as implementing "virtual" properties in the provided construct. Note that virtual properties override regular properties. Also, any parameter group must be fully defined outside of the context of an element. E.g., the properties in `RFParams` should not mean different things depending on the `kind` of the element. This ensures consistency and that we cannot accidentally "corrupt" the state of an element.

## How `withvalues` works

Each piece is there because the one before isn't enough. The code is slightly simplified.

### Step 1: what an element is today
```julia
qf = Quadrupole(Kn1=0.36, L=0.5)
```
`qf` has a single field, `pdict`: a dictionary with the element's numbers. I'll call this dictionary **A**.
```
A:  Kn1 = 0.36,  L = 0.5
```
On `main`, `qf.Kn1` reads from A, and `qf.Kn1 = 0.4` writes into A. If two tasks set different values at the same time, both write into A, and one destroys the other's value.

### Step 2: write into a copy
So inside `withvalues`, a task must not write into A. It copies A and writes into the copy, **B**:
```
A:  Kn1 = 0.36,  L = 0.5      (untouched)
B:  Kn1 = 0.4,   L = 0.5
```
New problem: `qf` still points to A. How does the task find B again?

### Step 3: a table that remembers the copies
Each `withvalues` makes a small table when it starts: "instead of this dictionary, use that one".
```
table:   A → B
```
In the code the table is a `PrivateValues`, and this list is its field `copies`.

New problem: `qf.Kn1` is just `qf.Kn1`. Nobody passes the table along. How does the getter find it?

### Step 4: the task carries the table
Julia has a feature for this, `ScopedValue`: a global variable that can have a **different value in each task**. Ours is called `PRIVATE`.
```julia
function withvalues(f, ...)
  table = new empty table
  with(PRIVATE => table) do     # from here on, in THIS task, PRIVATE is this table
    set the values              # qf.Kn1 = 0.4
    f()                         # your block
  end                           # here PRIVATE is what it was before: nothing
end
```
Any function can now ask "which table does the task I'm running in have?" That question is `_private()`. The answer is a table, or `nothing` outside every `withvalues`.

Now all the pieces are there, and getting and setting are short.

### Step 5: reading `qf.Kn1`
Before reading, the getter asks **which dictionary do I read?** That is `_pdict(qf)`:
```julia
A = the dictionary of qf
table = _private()
if table is nothing      → A       # not in a withvalues
if the table has A → B   → B       # this task has a copy
otherwise                → A       # nothing was set, so the original is right
```
Then it reads `Kn1` from that dictionary, as on `main`.

### Step 6: setting `qf.Kn1 = 0.4`
Before writing, the setter asks **which dictionary may I write to?** That is `_pdict!(qf)`:
```julia
A = the dictionary of qf
table = _private()
if table is nothing      → A       # not in a withvalues: as on main
if the table has A → B   → B       # the copy exists already
otherwise: copy A to B, note A → B in the table, → B
```
Then it writes 0.4 there. The only difference from `_pdict` is the last line: **writing makes a copy, reading never does.**

### Step 7: the whole example, one task
```julia
withvalues(qf => (; Kn1=0.4)) do
  qf.Kn1
end
qf.Kn1
```
1. `withvalues` makes an empty table and gives it to this task.
2. `qf.Kn1 = 0.4`: there is no copy yet, so A is copied to B, the table notes A → B, and 0.4 goes into B.
3. `qf.Kn1` in the block: the table says A → B, so it reads B: **0.4**.
4. The block ends, and the task has no table any more.
5. `qf.Kn1`: no table, so it reads A: **0.36**. A was never changed, so nothing had to be put back.

### Step 8: two tasks
Task 1 sets 0.4 and task 2 sets 0.5, on the same `qf`. Each called `withvalues`, so each has its own table:
```
task 1's table:   A → B     B: Kn1 = 0.4
task 2's table:   A → C     C: Kn1 = 0.5
```
Both now read `qf.Kn1`. Both start from the same `qf` and the same A, and both ask `_private()`. Task 1 gets its table and ends up at B; task 2 gets its own and ends up at C. A third task without a `withvalues` gets `nothing` and reads A.

If task 1 starts more tasks inside its block, Julia gives them task 1's table, so they see 0.4 too.

### Step 9: why `born`
```julia
q = withvalues() do
  Quadrupole(Kn1=0.3)
end
```
The constructor makes `q` with an empty dictionary **D** and then sets `Kn1 = 0.3`. By step 6, D would be copied to E, and 0.3 written into E. At the end the table is gone, and E with it. You would get `q` with the empty D.

But D didn't need protecting, since it was made in this block. So every dictionary remembers the table that was current when it was made: that is `born`. Step 6 gets one more question at the start:
```julia
was A made in this withvalues (born)?   → write into A itself
```
For `qf`, `born` is `nothing`, so it is copied. For `q` it is this table, so 0.3 goes straight into D.

### Step 10: a `withvalues` inside another
Each table also remembers the one around it, in its field `parent`. If the inner table has no entry for A, step 5 asks the outer one, and only then uses A.

That's the complete mechanism for an element. A `Context` works the same way, with its variables in place of A.
