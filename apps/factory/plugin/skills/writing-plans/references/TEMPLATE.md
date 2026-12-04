# The fields of a step

From `writing-plans`. Read when you write the steps: what each field of a step means, and what an engineer does with it.

## Fields

- **`description`**: what the step changes, in one or two sentences.
- **`title`** (optional): a short name, specific enough to be a commit subject.
- **`files`**: the files of the step, as paths from the repository root. Confirm each file with the code graph or by searching the code. Do not guess. A file that the step creates is `{path, new: true}`.
- **`done_when`**: two to five lines that a check can fail. Each line names a command to run or a behaviour to observe, with the result. Do not write "works correctly".
- **`est_loc`**: see [LOC-BUDGET.md](LOC-BUDGET.md).
- **`needs`**: the numbers of the earlier steps that this step needs. A step that reads the output of another step comes after it.

## What a step gives the engineer

The engineer builds each step with a test first. Each `done_when` line must let the engineer write these actions without a guess:

````markdown
### Step N: [Component name]

Files:
- Create: `exact/path/to/file.py`
- Modify: `exact/path/to/existing.py` (the `function()` block)
- Test: `tests/exact/path/to/test.py`

1. Write the failing test for the first done_when line

```python
def test_specific_behavior():
    result = function(input)
    assert result == expected
```

2. Run it and see it fail: `pytest tests/path/test.py::test_name -v`, expected: FAIL with "function not defined"
3. Write the smallest code that passes
4. Run it and see it pass: the same command, expected: PASS
5. Commit
````

A `done_when` line must give actions 1 and 2: a test to write, a command to run and an expected output. If it does not, no test can fail it yet. Write it again. A plan that changes only documentation has no test: each of its `done_when` lines names what a reader checks in the files or the diff.
