// Normalize only the offline reader's output. Keep the stored MusicXML intact so
// the same corrections apply to photos imported by older versions of the app.
function preparePhotoScore(xml) {
  const unchanged = {xml, breaks: "auto", photo: false};
  if (!xml.includes("<!-- homr-voice:")) return unchanged;
  const doc = new DOMParser().parseFromString(xml, "application/xml");
  if (doc.querySelector("identification encoding software")?.textContent !== "homr") return unchanged;

  let divisions, beats, unit;
  const measures = doc.querySelectorAll("part > measure");
  for (const measure of measures) {
    for (const attr of measure.querySelectorAll(":scope > attributes")) {
      divisions = Number(attr.querySelector("divisions")?.textContent ?? divisions);
      beats = Number(attr.querySelector("time > beats")?.textContent ?? beats);
      unit = Number(attr.querySelector("time > beat-type")?.textContent ?? unit);
    }
    const beat = divisions * 4 / unit * (unit === 8 && beats > 3 && beats % 3 === 0 ? 3 : 1);
    if (beat > 0 && Number.isFinite(beat)) normalizeMeasure(measure, beat);
  }
  const encoded = doc.querySelector('measure > print[new-system="yes"], measure > print[new-page="yes"]');
  return {xml: new XMLSerializer().serializeToString(doc), breaks: encoded ? "encoded" : "auto", photo: true};

  // homr interleaves hands with many small backups. Verovio can turn these into
  // extra rests. Reorder only when every voice is continuous and has the same span.
  function normalizeMeasure(measure, beat) {
    const voices = new Map(), moves = [];
    let cursor = 0, previous, pedal = null;
    for (const item of measure.children) {
      const tag = item.localName;
      // Pedal marks are anchored immediately before the matching bass attack.
      if (tag === "direction" && item.querySelector("pedal") && !item.querySelector("offset")) {
        if (pedal) return;
        pedal = item;
        continue;
      }
      if (pedal && (tag !== "note" || item.querySelector("chord"))) return;
      if (!voices.size && ["print", "attributes", "direction", "barline"].includes(tag)) continue;
      if (tag === "barline" && !item.nextElementSibling) continue;
      const duration = Number(item.querySelector("duration")?.textContent);
      if (!Number.isSafeInteger(duration) || duration <= 0) return;
      if (tag === "backup") {
        cursor -= duration;
        if (cursor < 0) return;
        previous = null;
        moves.push(item);
        continue;
      }
      if (tag !== "note" || item.querySelector("grace, time-modification")) return;
      const staff = item.querySelector("staff")?.textContent;
      const id = item.querySelector("voice")?.textContent;
      if (!staff || !id) return;
      const key = `${staff}:${id}`;
      if (!voices.has(key)) voices.set(key, {staff, end: 0, groups: []});
      const voice = voices.get(key);
      if (item.querySelector("chord")) {
        if (previous !== voice || voice.groups.at(-1).duration !== duration) return;
        voice.groups.at(-1).notes.push(item);
      } else {
        if (voice.end !== cursor) return;
        voice.groups.push({onset: cursor, duration, notes: [item], pedal});
        pedal = null;
        cursor += duration;
        voice.end = cursor;
      }
      previous = voice;
    }
    const parts = [...voices.values()].sort((a, b) => Number(a.staff) - Number(b.staff));
    if (pedal || !parts.length || !parts.every(v => v.end === parts[0].end)) return;
    const tail = measure.lastElementChild.localName === "barline" ? measure.lastElementChild : null;
    moves.forEach(move => move.remove());
    for (const [index, voice] of parts.entries()) {
      if (index) {
        const backup = doc.createElement("backup");
        const duration = doc.createElement("duration");
        duration.textContent = voice.end;
        backup.append(duration);
        measure.insertBefore(backup, tail);
      }
      const groups = voice.groups;
      if (!groups.some(g => g.notes.some(n => n.querySelector("beam")))) {
        const eighths = beats === 4 && unit === 4 && groups.length === 8 &&
          groups.every(g => g.duration === divisions / 2 && g.notes[0].querySelector("pitch"));
        addBeams(groups, eighths ? beat * 2 : beat);
      }
      for (const [i, group] of groups.entries()) {
        if (i) completeTie(groups[i - 1], group, beat);
        if (group.pedal) measure.insertBefore(group.pedal, tail);
        for (const note of group.notes) measure.insertBefore(note, tail);
      }
    }
  }

  function addBeams(groups, beat) {
    const levels = groups.map(({notes: [note]}) => {
      if (note.querySelector("rest")) return 0;
      return ["", "eighth", "16th", "32nd", "64th"].indexOf(note.querySelector("type")?.textContent);
    });
    for (const [i, group] of groups.entries()) {
      const note = group.notes[0];
      const sameBeat = j => groups[j] && Math.floor(groups[j].onset / beat) === Math.floor(group.onset / beat);
      const left = sameBeat(i - 1) ? levels[i - 1] : 0;
      const right = sameBeat(i + 1) ? levels[i + 1] : 0;
      if (left < 1 && right < 1) continue;
      for (let n = 1; n <= levels[i]; n++) {
        const beam = doc.createElement("beam");
        beam.setAttribute("number", n);
        beam.textContent = left >= n ? (right >= n ? "continue" : "end")
          : right >= n ? "begin" : left >= 1 ? "backward hook" : "forward hook";
        note.insertBefore(beam, note.querySelector("notations, lyric"));
      }
    }
  }

  // The reader can encode a tie on just the top note of a syncopated dyad.
  // Never infer a tie on a plain repeat, changed chord, or articulated reattack.
  function completeTie(a, b, beat) {
    if (a.notes.length !== 2 || b.notes.length !== 2 || a.duration >= beat || a.duration >= b.duration ||
        b.onset % beat !== 0 || b.notes.some(n => n.querySelector("articulations"))) return;
    const pitch = note => note.querySelector("pitch")?.textContent;
    const start = a.notes.find(n => n.querySelector('tie[type="start"]'));
    const stop = b.notes.find(n => n.querySelector('tie[type="stop"]'));
    if (!start || !stop || !pitch(start) || pitch(start) !== pitch(stop)) return;
    const source = a.notes.find(n => n !== start), dest = b.notes.find(n => n !== stop);
    if (!pitch(source) || pitch(source) !== pitch(dest) || source.querySelector("tie, tied") || dest.querySelector("tie, tied")) return;
    for (const [note, type] of [[source, "start"], [dest, "stop"]]) {
      const tie = doc.createElement("tie"), tied = doc.createElement("tied");
      tie.setAttribute("type", type);
      tied.setAttribute("type", type);
      note.querySelector("duration").after(tie);
      if (!note.querySelector("notations")) note.append(doc.createElement("notations"));
      note.querySelector("notations").prepend(tied);
    }
  }
}

// Verovio exposes tied continuations as note-ons too. Keep the visible notes,
// but make the first attack last through its continuations for practice and demo.
function joinPhotoTies(mei, starts, resolved) {
  const incoming = new Map();
  for (const tie of mei.getElementsByTagNameNS("*", "tie")) {
    const from = tie.getAttribute("startid")?.slice(1), to = tie.getAttribute("endid")?.slice(1);
    if (from && to) incoming.set(to, from);
  }
  const active = new Map();
  for (const entry of starts) {
    const time = entry.tstamp / 1000;
    for (const id of entry.on) {
      const note = resolved.get(id);
      if (!note) continue;
      const parent = active.get(incoming.get(note.id));
      if (parent && parent.note.pitch === note.pitch && Math.abs(parent.end - time) < 0.005) {
        parent.end = time + note.duration;
        parent.note.duration = parent.end - parent.time;
        active.set(note.id, parent);
        resolved.delete(id);
      } else {
        active.set(note.id, {note, time, end: time + note.duration});
      }
    }
  }
}
