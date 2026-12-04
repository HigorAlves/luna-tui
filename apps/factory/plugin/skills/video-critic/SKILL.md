---
name: video-critic
description: The order of work of the film critic and what each of the nine axes means
when_to_use: Use in the video_qa stage.
---

# Video critic

## The sheets

The prompt lists the contact sheets. The beats sheet has a frame 0.3 s after each scene starts. The hook sheet has a frame every half second from 0 to 3 s. The phone sheet has one small frame each second. Open each image when your engine can read images. When it cannot, judge from the rest and say so.

## Order

1. From the hook and beats sheets alone, write in one sentence what the film is about. If you cannot, the hook fails.
2. Compare with the scenarios and the transcript. Check that each scenario appears, in order. Check that the voice says what the sheet shows.
3. Read the measured report.
4. Score the nine axes.
5. List the defects. Name the weakest scene.

## The axes

- `hook`: the first 3 seconds say what the film is about.
- `clarity`: a viewer can follow each scene.
- `readability`: the text is large enough on the phone sheet.
- `motion`: the movement on screen helps and does not distract.
- `rhythm`: no scene is too long or too short for its words.
- `composition`: the subject of each frame is clear.
- `continuity`: one scene leads to the next.
- `truth`: the film shows nothing that the browser run did not do.
- `sync`: the voice matches the picture.

## Message

`message`: in two or three sentences, what stopped the film and what you could not see. No person reads it at the gate.
