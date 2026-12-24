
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

### Step 9: elements made inside a `withvalues`, and `born`
So far `qf` existed before the `withvalues`. Now an element is **made inside** one, and returned:
```julia
q = withvalues() do
  Quadrupole(Kn1=0.3)
end
q.Kn1                  # we want 0.3
```

#### What goes wrong with steps 1 to 8 alone
`Quadrupole(Kn1=0.3)` does two things, one after the other:

1. It makes `q` with a new dictionary. I'll call this dictionary **D**. `Kn1` is not in it yet.
2. It sets `q.Kn1 = 0.3`, with the same setter as everywhere else.

The setter follows step 6. There is a table, and it has no entry for D. So it copies D to a new dictionary **E**, notes D → E in the table, and writes 0.3 into E:
```
q → D:   no Kn1
table:   D → E     E: Kn1 = 0.3
```
In the block nobody notices: `q.Kn1` asks the table, finds E, and gives 0.3. But at the end of the block the table is gone, and E with it. `q` still points to D, which never got the value. So `q.Kn1` would be 0.0, without an error.

#### Why a copy is wrong here
A copy protects the *other tasks*, which use the original too. That is right for `qf`, which was made outside of the block, where others can have it. But D was made a moment ago in this block. No other task has it, so there is nobody to protect. The value belongs into D itself.

So the setter has to know whether an element was made in this block.

#### The mark
Each `withvalues` makes a small object when it starts, a `Mark`. It has only one purpose: to be recognized. The table has it in its field `mark`:
```
table:   mark: M
         copies: (empty)
```
Every element has a field `born`, next to its dictionary. When the element is made, the mark of the current `withvalues` is stored there, or `nothing` if there is none:
```
qf:  dictionary A,  born = nothing     (made outside)
q:   dictionary D,  born = M           (made in the block with the mark M)
```
Step 6 gets one more question, before it looks into the table:
```julia
A = the dictionary of the element
table = _private()
if table is nothing                → A       # not in a withvalues: write into the original
if born is the mark of the table   → A       # made in this block: write into it directly
if the table has A → B             → B       # the copy exists already
otherwise: copy A to B, note A → B in the table, → B
```

#### The example again, with `born`
1. `withvalues` starts. It makes the mark M and a table with it.
2. The constructor makes `q` with the dictionary D. The current mark is M, so `q.born = M`.
3. The constructor sets `q.Kn1 = 0.3`. The setter asks: is `q.born` the mark of the current table? Yes. So 0.3 goes directly into D. Nothing is copied, and the table stays empty.
4. The block ends, and the table is gone. `q` points to D, and D has 0.3.
5. `q.Kn1`: there is no table, so D is read: **0.3**.

It does not matter whether the constructor sets a value or you do it afterwards in the same block:
```julia
q = withvalues() do
  q = Quadrupole(L=0.5)
  q.Kn1 = 0.3            # q.born is M here too: directly into D
  q
end
q.Kn1                    # 0.3
```

#### Later, `q` is an element like all others
A mark never changes, and `born` neither. Each `withvalues` makes a new mark:
```julia
withvalues(q => (; Kn1=0.8)) do   # makes a new mark, M2
  q.Kn1                           # 0.8
end
q.Kn1                             # 0.3
```
1. `q.Kn1 = 0.8` is set. Is `q.born` the mark of the current table? `q.born` is M, the current mark is M2: no.
2. So D is copied as in step 6, and 0.8 goes into the copy. That is right: by now other tasks can have `q` too.
3. The block ends, and the copy is gone. D still has 0.3.

#### Together with a `Context`
```julia
c = Context()
q = withvalues(c => (; a=123)) do
  Quadrupole(Kn1=c.a)
end
q.Kn1                    # 123
c.a                      # an error: a is not defined
```
1. `c` is made outside, so `c.born` is `nothing`.
2. `withvalues` sets `c.a = 123`. `c` was not made in this block, so a copy of `c` is made, and `a = 123` goes into the copy. `c` itself has no `a`.
3. Before Julia calls `Quadrupole`, it computes `c.a`. The table has the copy of `c`, so this is the number 123. The constructor only gets that number.
4. The constructor makes `q` and sets `q.Kn1 = 123`. `q` was made in this block, so 123 goes into `q` itself.
5. The block ends. The copy of `c` is gone, and `q` has its 123.

With a deferred expression, `q` does not store a number but the instruction to look up `c.a`, which is done at every read:
```julia
q = withvalues(c => (; a=123)) do
  q = Quadrupole(Kn1=DefExpr(() -> c.a))
  q.Kn1                  # 123: c.a is read from the copy of c
  q
end
q.Kn1                    # an error: a is not defined. Now c itself is read, which has no a
c.a = 5
q.Kn1                    # 5
```

#### Why a mark, and not the table itself
The table would identify the block as well. But then `q` would keep it in memory:
```
q  →  the table  →  all private copies that were made in the block
```
Julia frees an object when nothing that is still in use points to it. As long as you have `q`, all these copies would stay, although nobody can need them after the block. With a mark:
```
q          →  the mark
the table  →  the mark
the table  →  all private copies
```
The table points to the mark, but the mark does not point to the table. After the block nothing points to the table any more, so Julia frees it with all copies. The mark stays as long as `q` does, because `q` points to it. So `born` can never refer to something that was freed, and no later `withvalues` can get the same mark by accident.

(`Mark` is a `mutable struct`, although nothing in it changes: two immutable objects with the same content are the same one for `===`, and all blocks would have the same mark.)

### Step 10: a `withvalues` inside another
```julia
qf = Quadrupole(Kn1=0.36, L=0.5)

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

**1. The outer one starts** and sets `Kn1 = 0.4`, as in step 7. A is the dictionary of `qf`, and B its copy:
```
outer table:   A → B     B: Kn1 = 0.4,  L = 0.5
```
**2. The inner one starts.** It makes a new, empty table, which is now the current one:
```
inner table:   (empty)   parent: the outer table
outer table:   A → B     B: Kn1 = 0.4,  L = 0.5
```
**3. `qf.Kn1` is read.** The getter looks for A in the inner table: no entry. Then it looks in the parent: A → B. So it reads B: 0.4. (If no table had an entry, it would read A.)

**4. `qf.L = 0.7`.** The inner table has no entry for A, so a copy is made, which I'll call C. It is a copy of what the inner block *sees*, which is B and not A. Else `Kn1` would be 0.36 again:
```
inner table:   A → C     C: Kn1 = 0.4,  L = 0.7
outer table:   A → B     B: Kn1 = 0.4,  L = 0.5
```
**5. `qf.Kn1` and `qf.L` are read.** The inner table now has A → C: 0.4 and 0.7.

**6. The inner block ends.** The outer table is the current one again. It has A → B: 0.4 and 0.5. The 0.7 is gone with C.

**7. The outer block ends.** There is no table, so A is read: 0.36 and 0.5.

#### Elements made in nested blocks
A mark also remembers the one around it, in its field `parent`. It is set when the mark is made, and never changes:
```
outer block:   mark M1,  parent: nothing
inner block:   mark M2,  parent: M1
```
The new question of step 9 is, in full: **is `born`, or its parent, or the parent of that, ..., the mark of the current table?** There are two cases.

**Made in the inner block, changed in the outer one:**
```julia
q = withvalues() do              # M1
  q = withvalues() do            # M2, its parent is M1
    Quadrupole(Kn1=0.3)          # q.born = M2
  end
  q.Kn1 = 0.5                    # the current mark is M1 again
  q
end
q.Kn1                            # 0.5
```
1. When 0.5 is set, the current mark is M1. `q.born` is M2: not the same.
2. The parent of M2 is M1: the same. So the answer is yes. The inner block was a part of the outer one, so `q` was made in both.
3. 0.5 goes directly into `q`, and stays after both blocks.

**Made in the outer block, changed in the inner one:**
```julia
withvalues() do                  # M1
  q = Quadrupole(Kn1=0.3)        # q.born = M1
  withvalues() do                # M2, its parent is M1
    q.Kn1 = 0.9                  # the current mark is M2
    q.Kn1                        # 0.9
  end
  q.Kn1                          # 0.3
end
```
1. When 0.9 is set, the current mark is M2. `q.born` is M1: not the same.
2. M1 has no parent. So the answer is no: `q` was there before the inner block started.
3. The dictionary of `q` is copied, and 0.9 goes into the copy, which is noted in the inner table. It is gone when the inner block ends.

So the marks are only followed from the inside to the outside. And as a mark only knows other marks, no table is kept in memory by them.

### Step 11: an element in a `Beamline`
```julia
qf = Quadrupole(Kn1=0.36, L=0.5)
d  = Drift(L=1.0)
bl = Beamline([qf, d, qf]; species_ref=Species("electron"), E_ref=5e9)
```

#### What a `Beamline` contains
`bl.line[1]` is **not** `qf`. It is a small new element whose dictionary says "for everything else, ask `qf`". It *inherits* from `qf`, and `qf` is its *parent*. There are three dictionaries to follow:

- **A**, of `qf`: the strengths and the length.
- **P1**, of `bl.line[1]`: its place in the beamline, the reference energy (only in the first element), and "my parent is `qf`".
- **P3**, of `bl.line[3]`: its place, and "my parent is `qf`".

```
bl.line[1] → P1:  place 1, E_ref,  parent: qf ─┐
                                               ├─→  A:  Kn1 = 0.36, L = 0.5
bl.line[3] → P3:  place 3,         parent: qf ─┘
```
`Kn1` exists only once, in A. That is why `bl.line[1].Kn1 = 0.38`, without a `withvalues`, also changes `qf` and `bl.line[3]`.

#### Reading `bl.line[1].Kn1`
1. The getter gets the dictionary P1. It has no `Kn1`.
2. P1 says "my parent is `qf`", so the getter reads `qf.Kn1`, in the same way.
3. That gets the dictionary A, and reads 0.36.

In a `withvalues`, 1 and 3 each ask the table, as in step 5: once for P1, and once for A.

#### Setting it on `qf`
```julia
withvalues(qf => (; Kn1=0.4)) do
  bl.line[1].Kn1        # 0.4
  bl.line[3].Kn1        # 0.4
end
```
The table gets an entry for A only:
```
table:   A → B      B: Kn1 = 0.4
```
`bl.line[1].Kn1` is read: there is no entry for P1, so P1 itself is read, which says "ask `qf`". For A there is an entry, so B is read: 0.4. `bl.line[3]` gets there in the same way, through P3. So a value that is set on `qf` is seen at both places, and nothing in the beamline had to be copied.

#### Setting it on the element in the beamline
```julia
withvalues(bl.line[1] => (; Kn1=0.4)) do
  bl.line[1].Kn1        # 0.4
  qf.Kn1                # 0.4
  bl.line[3].Kn1        # 0.4
end
qf.Kn1                  # 0.36
```
Now two dictionaries are copied, P1 and that of its parent, A:
```
table:   P1 → Q1    Q1: place 1, E_ref, parent: qf
         A  → B     B:  Kn1 = 0.4
```
**Why both?** `_pdict!` runs before the setter, and does not know what will be set:

- `bl.line[1].E_ref = 6e9` changes P1.
- `bl.line[1].Kn1 = 0.4` changes A, the dictionary of the parent.

So it makes both safe to write to:
```julia
copy P1
if P1 has a parent: do the same for the parent      # copies A
```
Without the second line, the setter would take the strengths of `qf` and write 0.4 into A itself, the original: all tasks would see it, and it would stay after the block. If only `E_ref` is set, the copy of A was not needed. It has the same values as A, so it does no harm.

The copy Q1 still says "my parent is `qf`", and not "my parent is B". `qf` is the key with which every task finds its own copy of A in its own table. The way is the same for all tasks, and only the table decides where it ends.

#### An element of one beamline in another
```julia
b2 = Beamline([bl.line[1], d]; species_ref=Species("electron"), E_ref=3e9)
```
This makes one more layer. The parent of `b2.line[1]` is `bl.line[1]`, and the parent of that is `qf`. With **R1** the dictionary of `b2.line[1]`:
```
b2.line[1] → R1:  place 1, E_ref = 3e9,  parent: bl.line[1]
bl.line[1] → P1:  place 1, E_ref = 5e9,  parent: qf
qf         → A:   Kn1 = 0.36, L = 0.5
```
Nothing new is needed for this. "Do the same for the parent" starts again at the parent, which has a parent too, and so on until there is none. So all three dictionaries are copied:
```julia
withvalues(b2.line[1] => (; Kn1=0.4)) do   # copies R1, P1 and A
  (b2.line[1].Kn1, bl.line[1].Kn1, qf.Kn1) # (0.4, 0.4, 0.4)
end
(b2.line[1].Kn1, bl.line[1].Kn1, qf.Kn1)   # (0.36, 0.36, 0.36)
```
Each reference energy is in a dictionary of its own, so in `withvalues(b2 => (; E_ref=4e9))` the one of `bl` stays 5e9.

That's the complete mechanism for elements. A `Context` works the same way, with its variables in place of A.
