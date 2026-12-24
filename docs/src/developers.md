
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
Without a `withvalues`, `qf.Kn1` reads from A, and `qf.Kn1 = 0.4` writes into A. If two tasks set different values at the same time, both write into A, and one destroys the other's value.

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
Then it reads `Kn1` from that dictionary.

### Step 6: setting `qf.Kn1 = 0.4`
Before writing, the setter asks **which dictionary may I write to?** That is `_pdict!(qf)`:
```julia
A = the dictionary of qf
table = _private()
if table is nothing      → A       # not in a withvalues: write into the original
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
So far `qf` existed before the `withvalues`. Now an element is **made inside** one, and returned:
```julia
q = withvalues() do
  Quadrupole(Kn1=0.3)
end
q.Kn1
```
We want 0.3. `Quadrupole(Kn1=0.3)` does two things, one after the other:

1. It makes `q` with a new dictionary **D**. `Kn1` is not in it yet.
2. It sets `q.Kn1 = 0.3`, with the same setter as everywhere else.

**With only steps 1 to 8, this goes wrong.** The setter in 2 follows step 6: there is a table, and it has no entry for D, so D is copied to E, and 0.3 is written into E:
```
q → D:   no Kn1
table:   D → E     E: Kn1 = 0.3
```
In the block nobody notices: `q.Kn1` asks the table, finds E, and gives 0.3. But at the end of the block the table is gone, and E with it. `q` still points to D, which never got the value. So `q.Kn1` is 0.0, without an error.

**Why was the copy wrong here?** A copy protects the other tasks, which use the original too. That is right for `qf`. But D was made a moment ago in this block: no other task has it, so there is nobody to protect. The value belongs into D itself.

So the setter has to know whether a dictionary was made in this block. That is what `born` is for. **When a dictionary is made, it stores in its field `born` which table was current at that moment:**
```
A.born = nothing         (qf was made outside of every withvalues)
D.born = this table      (q was made in this block)
```
Step 6 gets one more question, before it looks into the table:
```julia
A = the dictionary of the element
table = _private()
if table is nothing      → A       # not in a withvalues: write into the original
if A.born is this table  → A       # made in this block: write into it directly
if the table has A → B   → B       # the copy exists already
otherwise: copy A to B, note A → B in the table, → B
```
Now with `born`:

- `q.Kn1 = 0.3`: `D.born` is this table, so 0.3 goes directly into D. Nothing is copied, and the table stays empty.
- The block ends. `q` points to D, and D has 0.3.

**Why does `born` store the table, and not just "made in a `withvalues`"?** Because `q` is only special in the block that made it. Later it is an element like all others, which several tasks may use:
```julia
withvalues(q => (; Kn1=0.8)) do   # a new withvalues, with a new table
  q.Kn1                           # 0.8
end
q.Kn1                             # 0.3
```
`D.born` is the old table, not the current one. So the answer to the new question is no, D is copied as in step 6, and `q` keeps its 0.3.

### Step 10: a `withvalues` inside another
```julia
withvalues(qf => (; Kn1=0.4)) do     # the outer one
  withvalues() do                    # the inner one
    (qf.Kn1, qf.L)                   # (0.4, 0.5)
    qf.L = 0.7
    (qf.Kn1, qf.L)                   # (0.4, 0.7)
  end
  (qf.Kn1, qf.L)                     # (0.4, 0.5)
end
(qf.Kn1, qf.L)                       # (0.36, 0.5)
```
The inner block should see what the outer one has set, and what it sets itself should be gone when it ends. So each `withvalues` has a table of its own, and each table remembers the one around it, in its field `parent`.

**1. The outer one starts** and sets `Kn1 = 0.4`, as in step 7:
```
outer table:   A → B     B: Kn1 = 0.4,  L = 0.5
```
**2. The inner one starts.** It makes a new, empty table, which is now the current one:
```
inner table:   (empty)   parent: the outer table
outer table:   A → B     B: Kn1 = 0.4,  L = 0.5
```
**3. `qf.Kn1` is read.** The getter looks for A in the inner table: no entry. Then it looks in the parent: A → B. So it reads B: 0.4. (If no table had an entry, it would read A.)

**4. `qf.L = 0.7`.** The inner table has no entry for A, so a copy is made. It is a copy of what the inner block *sees*, which is B and not A. Else `Kn1` would be 0.36 again:
```
inner table:   A → C     C: Kn1 = 0.4,  L = 0.7
outer table:   A → B     B: Kn1 = 0.4,  L = 0.5
```
**5. `qf.Kn1` and `qf.L` are read.** The inner table now has A → C: 0.4 and 0.7.

**6. The inner block ends.** The outer table is the current one again. It has A → B: 0.4 and 0.5. The 0.7 is gone with C.

**7. The outer block ends.** There is no table, so A is read: 0.36 and 0.5.

That's the complete mechanism for an element. A `Context` works the same way, with its variables in place of A.
