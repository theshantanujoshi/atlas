---
name: Documentation issue
about: A documentation defect - wrong, stale, unclear or broken
title: ''
labels: ''
assignees: ''
---

## Which document

<!-- File path and, if useful, the heading. -->

## What is wrong

<!--
Pick one:
- the document contradicts the implementation
- the document contradicts another document
- a link, path, command or reference does not resolve
- the content is unclear or incomplete for its intended reader
- the content is out of date
-->

## Evidence

<!--
For a contradiction, cite the code or the other document. For a broken
reference, paste the link and what it should point at.
-->

## Suggested correction

<!-- Optional. A concrete proposal is welcome but not required. -->

## Did you check the links?

- [ ] I ran `pwsh -NoProfile -File tools/check-doc-links.ps1` and the reported
      breakage is not covered by that run.
