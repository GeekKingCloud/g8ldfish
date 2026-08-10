const { listNotes } = require("./notes");

if (listNotes().length < 2) {
  throw new Error("expected seeded notes");
}

console.log("sample-project-ok");

