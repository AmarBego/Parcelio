const assert = require("node:assert/strict")
const { execFileSync } = require("node:child_process")
const { mkdirSync, mkdtempSync, rmSync, writeFileSync } = require("node:fs")
const { tmpdir } = require("node:os")
const { dirname, join, resolve } = require("node:path")
const { test } = require("node:test")

const planner = resolve(__dirname, "../../.github/scripts/plan-android-release.sh")

function repository(t) {
  const cwd = mkdtempSync(join(tmpdir(), "parcelio-release-"))
  t.after(() => rmSync(cwd, { recursive: true, force: true }))

  const git = (...args) => execFileSync("git", args, { cwd, encoding: "utf8" })
  git("init", "--quiet", "--initial-branch=main", "--object-format=sha256")
  git("config", "user.name", "Release test")
  git("config", "user.email", "release@example.test")
  git("config", "commit.gpgSign", "false")
  git("config", "tag.gpgSign", "false")

  const commit = (path, value, tag) => {
    const filename = join(cwd, path)
    mkdirSync(dirname(filename), { recursive: true })
    writeFileSync(filename, value)
    git("add", "--", path)
    git("commit", "--quiet", "-m", path)
    if (tag) git("tag", "-a", tag, "-m", tag)
  }

  const plan = (tag, ...published) => execFileSync("bash", [planner, tag], {
    cwd,
    encoding: "utf8",
    input: published.join("\n"),
  })

  return { commit, plan, git }
}

test("builds the first Android release without a published baseline", (t) => {
  const { commit, plan } = repository(t)
  commit("parcelio_app/client.kt", "initial", "v0.2.0")
  assert.equal(plan("v0.2.0"), "build_android=true\nandroid_base=\n")
})

test("skips APKs for consecutive server-only tags", (t) => {
  const { commit, plan } = repository(t)
  commit("parcelio_app/client.kt", "initial", "v0.2.0")
  commit("priv/static/sw.js", "fix", "v0.2.1")
  commit("parcelio_app_other/notes.md", "unrelated", "v0.2.2")
  commit("parcelio_app/client.kt", "not tagged yet")
  assert.equal(plan("v0.2.1", "v0.2.0"), "build_android=false\nandroid_base=v0.2.0\n")
  assert.equal(plan("v0.2.2", "v0.2.0"), "build_android=false\nandroid_base=v0.2.0\n")
})

test("finds Android changes before the tagged commit, even after an unpublished tag", (t) => {
  const { commit, plan } = repository(t)
  commit("parcelio_app/client.kt", "initial", "v0.2.0")
  commit("parcelio_app/client.kt", "new", "v0.2.1")
  commit("priv/static/sw.js", "fix", "v0.2.2")
  assert.equal(plan("v0.2.2", "v0.2.0"), "build_android=true\nandroid_base=v0.2.0\n")
  commit("priv/static/sw.js", "another fix", "v0.2.3")
  assert.equal(plan("v0.2.3", "v0.2.0", "v0.2.2"), "build_android=false\nandroid_base=v0.2.2\n")
})

test("ignores a published APK tag on a different branch", (t) => {
  const { commit, git, plan } = repository(t)
  commit("parcelio_app/client.kt", "initial", "v0.2.0")
  git("switch", "--quiet", "-c", "other")
  commit("parcelio_app/client.kt", "unrelated", "v0.2.1")
  git("switch", "--quiet", "main")
  commit("priv/static/sw.js", "fix", "v0.2.2")
  assert.equal(plan("v0.2.2", "v0.2.1", "v0.2.0"), "build_android=false\nandroid_base=v0.2.0\n")
})

test("counts a path touched and then reverted within the release range", (t) => {
  const { commit, plan } = repository(t)
  commit("parcelio_app/client.kt", "initial", "v0.2.0")
  commit("parcelio_app/client.kt", "changed")
  commit("parcelio_app/client.kt", "initial", "v0.2.1")
  assert.equal(plan("v0.2.1", "v0.2.0"), "build_android=true\nandroid_base=v0.2.0\n")
})
