---
name: video-script
description: The timeline shape of a film and the rules that the machine checks
when_to_use: Use in the video_script and video_fix stages.
---

# Video script

## Script

`script` is markdown. For each scene, give the id, the title, the narration and one line on what is on screen.

## timeline.json

```json
{
  "meta": { "w": 1920, "h": 1080, "fps": 30, "dur": 60, "clock": "voice", "title": "Discounts in the cart", "commit": "<sha7>" },
  "scenes": [
    { "id": "hook", "title": "Discounts in the cart", "kind": "card", "start": 0, "end": 4, "text": "<narration>", "card": { "heading": "Discounts in the cart", "role": "hook" } },
    { "id": "add-coupon", "title": "<the approved scenario's title, verbatim>", "kind": "demo", "start": 4, "end": 30, "text": "<narration>" },
    { "id": "end", "title": "That is the change", "kind": "card", "start": 56, "end": 60, "text": "<narration>", "card": { "heading": "Shipped", "role": "end" } }
  ],
  "texts": [{ "role": "hook", "text": "Discounts in the cart", "px": 96, "from": 0, "to": 4 }],
  "terms": ["coupon"],
  "facts": [{ "claim": "Saves 30% on the sample cart", "source": "qa-manifest.json: total row" }]
}
```

- A scene of kind `card` is a title scene: the hook first, the end last, a chapter only when it helps. A scene of kind `demo` shows one approved scenario.
- Scene ids use lower-case letters, digits, `-` and `_`.
- The scenes are contiguous. The first starts at 0. Each starts where the last one ended. The last one ends at `meta.dur`.
- `facts`: each fact has a `claim` and a `source`: a file, a manifest row or a step.
- Write `{shown|spoken}` where an identifier is shown one way and said another way.

## Rules that the machine checks

An error stops the film.

- One `demo` scene for each approved scenario, with the title copied without a change.
- The film is not longer than the limit that the prompt gives.
- A `hook` text starts by 3 s. Its `px` is at least 84 at 1080. The `px` of a `cta` or `term` text is at least 48.
- A digit in on-screen text or in a caption needs a `facts` entry that contains it. Else the text must say `SCHEMATIC` or `Example data`.

The critic sees these warnings: a read time under `max(1.5, 1 + 0.3 x words)` seconds, narration over 3 words a second, a film under 30 s, and no `terms`.

## Narration

- Write sentences of 8 to 18 words, at most 3 words a second.
- Describe what the viewer sees now.
- Define a term the first time that you use it, and list it in `terms`.
