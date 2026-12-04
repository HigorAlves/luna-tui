---
name: tdd
description: Test-driven development with the red-green-refactor loop.

when_to_use: Use when a stage writes or designs tests.

license: MIT
metadata:
  source: Derived from https://github.com/mattpocock/skills (audit pin 5beb35b)
---

# Test-Driven Development

This skill says what a good test is and where a test goes. Part 1 is for each stage that loads the skill. Part 2 is for a stage that writes production code.

Use the words of the domain of the project in test names and interfaces. Use `GLOSSARY.md` when it exists. Respect the ADRs of the area that you change.

## Part 1: good tests

### What a good test is

A test checks behaviour through a public interface, not an implementation detail. The code can change completely, and the test stays the same.

A good test reads like a specification. "user can checkout with valid cart" says which capability exists. The test still passes after a refactor, because it does not depend on the internal structure.

[references/tests.md](references/tests.md) has good and bad examples. [references/mocking.md](references/mocking.md) says when to mock.

### Seams: where tests go

A **seam** is the public boundary that you test at. At a seam, you see the behaviour without reaching inside.

- Before you write a test, write down the seams under test.
- A seam comes from the scenario: its given, when and then. Do not write a test at a seam that no scenario implies.
- You cannot test everything. Choose the seams first, so that the tests cover the critical paths and the complex logic.
- For each seam, write one line on what it catches and what it misses. Put the lines in your summary.

When the shape of the interface is the question, read [references/deep-modules.md](references/deep-modules.md) and [references/interface-design.md](references/interface-design.md).

### Anti-patterns of a single test

- **Coupled to the implementation.** The test mocks internal collaborators, tests private methods, or checks through a side channel. An example of a side channel is a database query in place of the interface. The sign: the test breaks after a refactor, but the behaviour did not change.
- **Tautological.** The assertion computes the expected value the same way as the code, so the test can never disagree with the code. An example is `expect(add(a, b)).toBe(a + b)`. Take each expected value from an independent source: a known literal, a worked example or the spec.

### Checklist for each test

```
[ ] Test written at a seam that a scenario implies
[ ] Test describes behaviour, not implementation
[ ] Test uses the public interface only
[ ] Test would survive an internal refactor
[ ] Expected values from an independent source
```

## Part 2: the loop

This part is for a stage that writes production code (`implementing`, `ui_design`, `addressing`).

### Red first

Write the failing test first. Run it and read the failure. Then write only enough code to make it pass.

### The cycle

1. Write one test that checks one behaviour. Run it: it fails.
2. Write the smallest code that makes it pass. Run it: it passes.
3. Go to the next behaviour.

- Work at one seam with one test at a time.
- Do not write the code for several tests before you run one.
- Do not write code for a test that does not exist yet.

### After the tests pass

You may make the code of this slice clearer. Change only code that this slice added or changed. Run the tests again. Do not refactor while a test is red. [references/refactoring.md](references/refactoring.md) lists what to look for.

### Checklist for each cycle

```
[ ] The test failed before the code existed
[ ] The code is the smallest that makes the test pass
[ ] No code for a future test
```
