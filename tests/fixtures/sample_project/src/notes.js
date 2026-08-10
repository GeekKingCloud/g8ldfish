const notes = [
  { id: 1, title: "Plan handoff", status: "ready" },
  { id: 2, title: "Prompt audit", status: "done" }
];

function listNotes() {
  return notes.slice();
}

module.exports = { listNotes };

