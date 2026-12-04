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

The engineer builds each step with a test first. Name the files of the step so that the engineer does not guess:

```markdown
### Step N: [Component name]

Files:
- Create: `exact/path/to/file.py`
- Modify: `exact/path/to/existing.py` (the `function()` block)
- Test: `tests/exact/path/to/test.py`
```

Each `done_when` line names a test to write, a command to run and the expected output, for example `pytest tests/path/test.py::test_name -v` fails with "function not defined". If a line does not, no test can fail it yet. Write it again. A plan that changes only documentation has no test: each of its `done_when` lines names what a reader checks in the files or the diff.
