# Smell baseline

A fixed set of Fowler code smells (_Refactoring_, ch. 3). The standards review applies them in every review, also when the repository documents nothing. Two rules bind them:

- **The repository overrides.** A documented standard of the repository (the list in SKILL.md) always wins. Where it allows something that the baseline would flag, do not report the smell.
- **Always a judgement.** Each smell is a labelled heuristic ("possible Feature Envy"), never a hard breach. Report it with severity `suggestion` (a `nit` in the `verifying` stage): it never blocks. Skip anything that a tool already enforces.

Each smell reads *what it is* → *how to correct it*. Match it against the diff only, never against code that the change did not touch.

- **Mysterious Name**: a function, variable or type whose name does not say what it does or holds. → Rename it. If no clear name comes, the design is not clear.
- **Duplicated Code**: the same logic appears in more than one hunk or file of the change. → Extract the shared logic and call it from both.
- **Feature Envy**: a method that uses another object's data more than its own. → Move the method to the data that it uses.
- **Data Clumps**: the same few fields or parameters travel together. → Put them in one type and pass that.
- **Primitive Obsession**: a primitive or a string stands for a domain concept that needs its own type. → Give the concept its own small type.
- **Repeated Switches**: the change repeats the same `switch` or `if` cascade on one type. → Use polymorphism, or one shared map.
- **Shotgun Surgery**: one logical change needs edits in many files of the diff. → Put what changes together in one module.
- **Divergent Change**: one file or module changes for several unrelated reasons. → Split it, so that each module changes for one reason.
- **Speculative Generality**: an abstraction, a parameter or a hook that the spec does not need. → Delete it until a real need exists.
- **Message Chains**: a long `a.b().c().d()` walk that the caller should not depend on. → Hide the walk behind one method on the first object.
- **Middle Man**: a class or a function that mostly passes calls on. → Remove it, and call the real target directly.
- **Refused Bequest**: a subclass or an implementer that ignores or overrides most of what it inherits. → Drop the inheritance and use composition.

## Finding shape

- `title`: `possible <Smell>`.
- `body`: quote the hunk in one line, then the correction, terse.
- `severity`: `suggestion` (a `nit` in the `verifying` stage).
- `confidence`: the finding rules in SKILL.md apply.
