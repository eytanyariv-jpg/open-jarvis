---
name: big-task
description: The standard way to make any deliverable the owner will show someone (demo, deck, one-pager, proposal, report, plan, landing page). Use for any task that ends in something another person reads or sees.
---
Two things usually go wrong: the work uses the wrong information, and it looks weak. This skill fixes both: gather, plan, build from a template, then pass a review gate before the owner sees it.

Make a work folder (`work/<date>-<slug>/`) and keep every file there.

## 1. Gather

1. Collect every source that bears on the ask: the email or message thread (the whole thread and attachments), meeting transcripts and prep notes, the CRM, docs, the owner's notes in `memory/` and `brain/`.
2. Write `brief.md`: who it is for, when (the owner's time zone), what it is for, and **their asks quoted word for word with the source**. Add the owner's own asks the same way.
3. Write `facts.md`: every number, name, date and claim you will use, each with its source. Mark each **verified** (from a system of record) or **owner says** (stated, not reconciled). Never mix them silently. If two sources disagree, write both down and use the more conservative one.

## 2. Plan

Write `outline.md` before building: the one thing the audience should walk away believing, then 5 to 10 sections in order, each with its point and the facts it uses. Cut anything that doesn't serve the one thing.

## 3. Build

- Start from `template.html` in this skill folder (swap in your own brand tokens once in `brain/TASTE.md`). Copy only the section blocks you need.
- A live product demo beats mock screens; mock only what doesn't exist yet and label it.
- Financials: one clear table and at most one chart. Label every figure verified or owner says, with the date. Use ranges, not false precision.
- Write in the owner's voice (`brain/VOICE.md`): plain, confident, short.

## 4. Review gate

1. Render and look: `node .claude/skills/big-task/shoot.cjs <file> <work folder>` screenshots desktop and phone.
2. Ask a fresh reviewer (a new agent or thread with no memory of the build) to score it against `review.md`, writing `review.md` into the work folder with pass/fail per check.
3. Fix every fail and run the gate again. Two rounds at most; anything still failing goes to the owner as a named gap.

## 5. Deliver

Put it where the owner can open it on a phone, attach the source files, and say in two lines what it is and what is still a gap.
