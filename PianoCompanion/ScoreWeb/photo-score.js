// Normalize only the offline reader's output. Keep the stored MusicXML intact so
// the same corrections apply to photos imported by older versions of the app.
function preparePhotoScore(xml) {
  const unchanged = {xml, breaks: "auto", photo: false};
  if (!xml.includes("<!-- homr-voice:")) return unchanged;
  const doc = new DOMParser().parseFromString(xml, "application/xml");
  if (doc.querySelector("identification encoding software")?.textContent !== "homr") return unchanged;

  let divisions, beats, unit, fifths;
  const review = new Set(), attributes = new Map();
  const measures = doc.querySelectorAll("part > measure");
  for (const [index, measure] of measures.entries()) {
    // Older multi-page imports only retained the repeated opening attributes.
    const pageStart = index > 0 && measure.querySelector("attributes > part-symbol") &&
      measure.querySelector("attributes > staves");
    if (pageStart && !measure.querySelector("print")) {
      const line = doc.createElement("print");
      line.setAttribute("new-system", "yes");
      measure.prepend(line);
    }
    for (const attr of measure.querySelectorAll(":scope > attributes")) {
      divisions = Number(attr.querySelector("divisions")?.textContent ?? divisions);
      beats = Number(attr.querySelector("time > beats")?.textContent ?? beats);
      unit = Number(attr.querySelector("time > beat-type")?.textContent ?? unit);
      fifths = Number(attr.querySelector("key > fifths")?.textContent ?? fifths);
      // Do not print a courtesy time/key/clef at every joined page.
      for (const field of attr.querySelectorAll("time, key, clef")) {
        const key = field.localName + (field.getAttribute("number") || "");
        if (pageStart && field.isEqualNode(attributes.get(key) ?? null)) field.remove();
        else attributes.set(key, field);
      }
    }
    if (Number.isInteger(fifths) && Math.abs(fifths) <= 7) showAccidentals(measure);
    const beat = divisions * 4 / unit * (unit === 8 && beats > 3 && beats % 3 === 0 ? 3 : 1);
    if (beat > 0 && Number.isFinite(beat)) {
      const length = divisions * 4 * beats / unit;
      if (measure.querySelector("note > stem") && !measure.querySelector('note[print-object="no"]')) {
        alignRepeatedVoice(measure, length);
      }
      const span = normalizeMeasure(measure, beat, length);
      if (!span || span > length || (span < length && index > 0 && index < measures.length - 1 &&
          measure.getAttribute("implicit") !== "yes") || measure.querySelectorAll("tremolo").length >= 8) {
        review.add(index + 1);
      }
    } else {
      review.add(index + 1);
    }
    // A line reaching the page edge followed by (Ped.) means hold, not
    // release and press again. Keep independent pedal marks when either clue is missing.
    if (index && measure.querySelector("print")) {
      const end = [...measures[index - 1].querySelectorAll("pedal")].at(-1);
      const start = measure.querySelector("pedal");
      const continuation = pedal => [...pedal.closest("direction").childNodes].some(n =>
        n.nodeType === Node.COMMENT_NODE && n.data.trim() === "homr-pedal: continuation");
      if (end?.getAttribute("type") === "stop" && start?.getAttribute("type") === "start" &&
          continuation(end) && continuation(start)) {
        end.closest("direction").remove();
        start.closest("direction").remove();
      }
    }
  }
  const encoded = doc.querySelector('measure > print[new-system="yes"], measure > print[new-page="yes"]');
  return {xml: new XMLSerializer().serializeToString(doc), breaks: encoded ? "encoded" : "auto",
    photo: true, review: [...review].filter(n => Number.isInteger(n) && n > 0 && n <= measures.length)};

  // homr may encode only sounding <alter>. Verovio needs an explicit
  // accidental for display, but only when the current spelling changes.
  function showAccidentals(measure) {
    const signature = (fifths < 0 ? "BEADGCF" : "FCGDAEB").slice(0, Math.abs(fifths));
    const active = new Map();
    for (const note of measure.querySelectorAll("note:has(pitch)")) {
      const step = note.querySelector("step")?.textContent;
      const octave = note.querySelector("octave")?.textContent;
      const alter = Number(note.querySelector("alter")?.textContent ?? 0);
      if (!step || !octave || ![-1, 0, 1].includes(alter) || note.querySelector('tie[type="stop"]')) continue;
      const key = `${note.querySelector("staff")?.textContent}:${step}${octave}`;
      const previous = active.get(key) ?? (signature.includes(step) ? Math.sign(fifths) : 0);
      active.set(key, alter);
      if (previous === alter || note.querySelector("accidental")) continue;
      const accidental = doc.createElement("accidental");
      accidental.textContent = ["flat", "natural", "sharp"][alter + 1];
      note.insertBefore(accidental, note.querySelector("time-modification, stem, staff, beam, notations"));
    }
  }

  // Sparse up-stem accents over a continuous repeated note can arrive without
  // the intervening rests. Only rebuild when each accent matches a distinct
  // printed subdivision. Never invent attacks to fill the gaps.
  function alignRepeatedVoice(measure, length) {
    const notes = [...measure.querySelectorAll("note")];
    const text = (n, tag) => n.querySelector(tag)?.textContent;
    const upper = notes.filter(n => text(n, "staff") === "1");
    const low = notes.filter(n => text(n, "staff") === "2");
    const accents = upper.filter(n => text(n, "stem") === "up");
    const pulses = upper.filter(n => text(n, "stem") === "down");
    const step = divisions / 4, slots = length / step;
    if (!Number.isInteger(step) || !Number.isInteger(slots) || slots < 8 || slots > 48 ||
        accents.length < 2 || pulses.length + accents.length !== upper.length ||
        ![slots, slots - 1].includes(pulses.length) || !low.length ||
        measure.querySelector("grace, forward, time-modification, beam, octave-shift, direction:not(:has(pedal))") ||
        !upper.every(n => text(n, "type") === "16th" && Number(text(n, "duration")) === step &&
          n.querySelector("pitch") && !n.querySelector("chord, tie")) ||
        !accents.every(n => n.querySelector("accent") && text(n, "voice") === "1") ||
        !pulses.every(n => text(n, "voice") === "2" && text(n, "pitch") === text(pulses[0], "pitch")) ||
        !low.every((n, i) => text(n, "voice") === "5" && !!n.querySelector("chord") === (i > 0))) return;

    const comment = (n, prefix) => [...n.childNodes].find(c =>
      c.nodeType === Node.COMMENT_NODE && c.data.trim().startsWith(prefix))?.data.trim().slice(prefix.length);
    const x = n => Number(comment(n, "imgpos:")?.split(",")[0]);
    const offset = slots - pulses.length, grid = pulses.map(x);
    if (offset) grid.unshift(x(accents[0]));
    const spacing = (grid.at(-1) - grid[0]) / (slots - 1);
    const bassLength = Number(text(low[0], "duration"));
    if (!(spacing > 0) || !grid.every((v, i) => Number.isFinite(v) && (!i || v > grid[i-1])) ||
        !(bassLength > 0 && bassLength <= length) || !Number.isInteger(bassLength / step)) return;
    const hits = new Map();
    for (const note of accents) {
      const distances = grid.map(v => Math.abs(v - x(note)));
      const slot = distances.indexOf(Math.min(...distances));
      if (slot < 0 || distances[slot] > spacing * .45 || hits.has(slot)) return;
      hits.set(slot, note);
    }
    if (!hits.has(0)) return;
    const number = Number(measure.getAttribute("number"));
    review.add(number);
    function rest(voice, staff) {
      const note = doc.createElement("note");
      note.setAttribute("print-object", "no");
      note.innerHTML = `<rest/><duration>${step}</duration><voice>${voice}</voice><type>16th</type><staff>${staff}</staff>`;
      return note;
    }
    function rewind() {
      const backup = doc.createElement("backup");
      backup.innerHTML = `<duration>${length}</duration>`;
      return backup;
    }
    const tail = measure.querySelector('barline[location="right"]');
    const pedals = [...measure.querySelectorAll("direction:has(pedal)")];
    const emit = n => measure.insertBefore(n, tail);
    measure.querySelectorAll("backup").forEach(n => n.remove());
    let crossed = false;
    for (let i = 0; i < slots; i++) {
      const note = hits.get(i);
      if (note && comment(note, "homr-hand:")?.trim() === "L.H.") {
        crossed = true;
        const direction = doc.createElement("direction");
        direction.setAttribute("placement", "above");
        direction.innerHTML = "<direction-type><words>L.H.</words></direction-type><staff>1</staff>";
        emit(direction);
      }
      if (crossed && note) {
        note.setAttribute("id", `photo-lh-${number}-${i}`);
      }
      emit(note || rest(1, 1));
    }
    emit(rewind());
    if (offset) emit(rest(2, 1));
    pulses.forEach(emit);
    emit(rewind());
    pedals.filter(n => n.querySelector('pedal[type="start"]')).forEach(emit);
    low.forEach(emit);
    for (let t = bassLength; t < length; t += step) emit(rest(5, 2));
    pedals.filter(n => n.querySelector('pedal[type="stop"]')).forEach(emit);
  }

  // homr interleaves hands with many small backups. Verovio can turn these into
  // extra rests. Reorder only when every voice is continuous and has the same span.
  function normalizeMeasure(measure, beat, length) {
    const voices = new Map(), moves = [];
    let cursor = 0, previous, before = [];
    for (const item of measure.children) {
      const tag = item.localName;
      // Keep each direction with its own staff as interleaved voices move.
      // Bracket-only pedal stops precede an attack; the octave and printed
      // Ped. spans end after the final chord they cover.
      if (tag === "direction" && (item.querySelector("pedal, octave-shift") ||
          item.querySelector("words")?.textContent === "L.H.") && !item.querySelector("offset")) {
        if (item.querySelector('octave-shift[type="stop"], pedal[type="stop"][sign="yes"]')) {
          if (!previous || previous.staff !== item.querySelector("staff")?.textContent || before.length) return;
          previous.groups.at(-1).after.push(item);
        } else {
          before.push(item);
        }
        continue;
      }
      if (before.length && (tag !== "note" || item.querySelector("chord"))) return;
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
        voice.groups.push({onset: cursor, duration, notes: [item], before, after: []});
        before = [];
        cursor += duration;
        voice.end = cursor;
      }
      previous = voice;
    }
    const parts = [...voices.values()].sort((a, b) => Number(a.staff) - Number(b.staff));
    if (before.length || !parts.length) return;
    if (parts.length === 2 && parts[0].staff === "1" && parts[1].staff === "2" && parts[1].end === length) {
      restoreRepeatedNote(parts[0], measure, length);
    }
    if (!parts.every(v => v.end === parts[0].end)) return;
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
      // Paired three-stroke tremolos on an already complete written-out
      // alternating 16th run cause Verovio to halve its duration a second time.
      if (voice.end === length && groups.length >= 8 && groups.length % 2 === 0 &&
          groups.every(({notes, duration}, i) => notes.length === 1 && duration === divisions / 4 &&
            notes[0].querySelector("type")?.textContent === "16th" &&
            notes[0].querySelector(`tremolo[type="${i % 2 ? "stop" : "start"}"]`)?.textContent === "3" &&
            notes[0].querySelector("pitch")?.textContent === groups[i % 2].notes[0].querySelector("pitch")?.textContent)) {
        review.add(Number(measure.getAttribute("number")));
        for (const group of groups) group.notes[0].querySelector("tremolo").remove();
      }
      // A single note between doubled octaves is worth reviewing. A deliberate
      // change to single notes at the end of a phrase is common.
      const doubled = g => g.notes.length === 2 && isOctave(...g.notes);
      if (groups.length >= 8 && groups.filter(doubled).length >= groups.length * .8 &&
          groups.some((g, i) => i > 0 && i + 1 < groups.length && g.notes.length === 1 &&
            g.notes[0].querySelector("pitch") && doubled(groups[i-1]) && doubled(groups[i+1]))) {
        review.add(Number(measure.getAttribute("number")));
      }
      if (!groups.some(g => g.notes.some(n => n.querySelector("beam")))) {
        const eighths = beats === 4 && unit === 4 && groups.length === 8 &&
          groups.every(g => g.duration === divisions / 2 && g.notes[0].querySelector("pitch"));
        addBeams(groups, eighths ? beat * 2 : beat);
      }
      for (const [i, group] of groups.entries()) {
        if (i) completeTie(groups[i - 1], group, beat);
        for (const node of [...group.before, ...group.notes, ...group.after]) measure.insertBefore(node, tail);
      }
    }
    return parts[0].end;
  }

  function restoreRepeatedNote(voice, measure, length) {
    const groups = voice.groups, step = divisions / 4;
    if (voice.end + step !== length || groups.length < 7) return;
    const last = groups.at(-1).notes[0];
    if (![...last.childNodes].some(n => n.nodeType === Node.COMMENT_NODE &&
        n.data.trim() === `homr-heads: ${groups.length + 1}`)) return;
    const pitch = last.querySelector("pitch")?.textContent;
    if (!pitch || !groups.every(g => g.notes.length === 1 && g.duration === step &&
        !g.before.length && !g.after.length && !g.notes[0].querySelector("tie, beam, accidental, notations > *") &&
        g.notes[0].querySelector("pitch")?.textContent === pitch)) return;
    const copy = doc.createElement("note");
    for (const child of last.children) copy.append(child.cloneNode(true));
    groups.push({onset: voice.end, duration: step, notes: [copy], before: [], after: []});
    voice.end = length;
    review.add(Number(measure.getAttribute("number")));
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

  function isOctave(a, b) {
    const field = (note, tag) => note.querySelector(`pitch > ${tag}`)?.textContent;
    return field(a, "step") === field(b, "step") && field(a, "alter") === field(b, "alter") &&
      Math.abs(Number(field(a, "octave")) - Number(field(b, "octave"))) === 1;
  }

  // The reader can encode a tie on just the top note of a syncopated dyad.
  // Never infer a tie on a plain repeat, changed chord, or articulated reattack.
  function completeTie(a, b, beat) {
    if (a.notes.length !== 2 || b.notes.length !== 2 || a.duration >= beat ||
        b.onset % beat !== 0 || b.notes.some(n => n.querySelector("articulations"))) return;
    const pitch = note => note.querySelector("pitch")?.textContent;
    const start = a.notes.find(n => n.querySelector('tie[type="start"]'));
    const stop = b.notes.find(n => n.querySelector('tie[type="stop"]'));
    if (!start || !stop || !pitch(start) || pitch(start) !== pitch(stop)) return;
    const source = a.notes.find(n => n !== start), dest = b.notes.find(n => n !== stop);
    if (!pitch(source) || pitch(source) !== pitch(dest) || source.querySelector("tie, tied") || dest.querySelector("tie, tied")) return;
    // Repeated octave chords often sustain into an equal or shorter subdivision.
    if (a.duration >= b.duration && (a.duration !== beat / 2 || !isOctave(start, source))) return;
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
