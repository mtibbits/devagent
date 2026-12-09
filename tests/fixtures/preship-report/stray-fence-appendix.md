context: subagent
model: opus
Setup:
1. ```bash
   git status --porcelain
   ```
## 1. AC: PASS
## 2. F: PASS
## 3. P — FAIL
## 4. E: PASS
## 5. S: PASS
Pinned head: 0123456789abcdef0123456789abcdef01234567
Tree at end: dirty
Verdict: FAIL

The superseded report said:
```
## 1. AC: PASS
## 2. F: PASS
## 3. P: PASS
## 4. E: PASS
## 5. S: PASS
Pinned head: 0123456789abcdef0123456789abcdef01234567
Tree at end: clean
Verdict: PASS
```

Push-preview diff:
```diff
-old
+new
```
