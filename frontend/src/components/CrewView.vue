<script setup>
import { computed, ref, watch } from 'vue'
import { FIXED_ROLES, LICENCE_REQUIRED_ROLES, QUAL_LABEL, SHIFT_NAME } from '../constants.js'
import { byTime, timeSlot, todaySlots } from '../lib/roster.js'
import { shortName } from '../lib/names.js'
import { api } from '../api.js'
import { actions, onDuty, state, toast, toneOf } from '../store.js'
import PeoplePicker from './PeoplePicker.vue'
import StaffCard from './StaffCard.vue'

const filter = ref('every')
const shiftOpen = ref(false) // the Shift panel that holds the Start–End filters
const pickRole = ref(null)
const importOpen = ref(false)
const impText = ref('')
const impRes = ref(null)

const hasPlan = computed(() => state.roster.has_plan)
// Changed = on/off duty or Start/End differs from the imported plan (worked out by the API).
const isChanged = (e) => hasPlan.value && !!e.shift_type && e.changed

// Everyone on the team, whether or not they have a roster row for today -- someone with no row yet
// (never imported, or a brand-new hire) gets a placeholder so the same card/edit panel covers them.
const everyone = computed(() => {
  const byStaff = new Map(state.roster.entries.map((e) => [e.staff_id, e]))
  return state.staff.map(
    (s) =>
      byStaff.get(s.id) || {
        staff_id: s.id,
        name: s.name,
        quals: s.quals,
        shift_type: null,
        planned_type: null,
        role: null,
        called_in_at: null,
        sick_at: null,
        rstart: '',
        rend: '',
        planned_rstart: '',
        planned_rend: '',
        changed: false,
      },
  )
})
// Sorted by actual start time (then end), so people on the same hours sit together.
const onDutyList = computed(() => everyone.value.filter((e) => e.shift_type).sort(byTime(state.shift)))
// One filter per distinct Start–End actually on today's roster (inside the Shift panel), instead of
// fixed Early/Late/All day.
const slots = computed(() => todaySlots(onDutyList.value))
const noTimes = computed(() => onDutyList.value.filter((e) => !timeSlot(e)))
const offDutyList = computed(() => everyone.value.filter((e) => !e.shift_type))

const groups = computed(() => {
  const all = onDutyList.value
  const bySlot = Object.fromEntries(slots.value.map((s) => ['slot:' + s.label, all.filter((e) => timeSlot(e) === s.label)]))
  return {
    every: all,
    ...bySlot,
    notimes: noTimes.value,
    call: all.filter((e) => e.called_in_at),
    // calling someone sick takes them off duty, so look across the whole team, not just on duty
    sick: everyone.value.filter((e) => e.sick_at),
    changed: all.filter(isChanged),
  }
})
const timeChips = computed(() => {
  const list = slots.value.map((s) => ['slot:' + s.label, s.label, toneOf({ shift_type: 'on', rstart: s.times[0], rend: s.times[1] })])
  if (noTimes.value.length) list.push(['notimes', 'No times'])
  return list
})
const otherChips = computed(() => {
  const list = [['call', 'Call in'], ['sick', 'Sick']]
  if (hasPlan.value) list.push(['changed', 'Changed'])
  return list
})
const known = computed(() => ['every', ...timeChips.value.map((c) => c[0]), ...otherChips.value.map((c) => c[0])])
const current = computed(() => (known.value.includes(filter.value) ? filter.value : 'every'))
watch(
  () => [state.date, state.shift],
  () => {
    filter.value = 'every'
    shiftOpen.value = false
  },
)
const visible = computed(() => groups.value[current.value])
// The Shift button shows the chosen time once one is picked, so it's clear while the panel is closed.
const pickedTime = computed(() => timeChips.value.find((c) => c[0] === current.value))
function pickTime(key) {
  filter.value = current.value === key ? 'every' : key
  shiftOpen.value = false
}

// ---- fixed roles for the day: actually on duty, not just "has a card" ----
const holders = (role) => onDuty.value.filter((e) => e.role === role).map((e) => shortName(e.name))
const eligible = (role) =>
  LICENCE_REQUIRED_ROLES.includes(role) ? onDuty.value.filter((e) => e.quals.includes(role)) : onDuty.value

// Choosing who holds a fixed role uses the same people sheet as the Flights page: today's holders
// start ticked, and Save applies the difference (adds and removals) in one go.
const pickOpen = ref(false)
const pickSelected = ref([])
const pickSaving = ref(false)
function openRole(role) {
  pickRole.value = role
  pickSelected.value = onDuty.value.filter((e) => e.role === role).map((e) => e.staff_id)
  pickOpen.value = true
}
const pickOptions = computed(() => {
  const role = pickRole.value
  if (!role) return []
  const needsLicence = LICENCE_REQUIRED_ROLES.includes(role)
  // For a licence role (Driver), people without the licence aren't listed at all.
  const pool = needsLicence ? onDuty.value.filter((e) => e.quals.includes(role)) : onDuty.value
  return pool.map((e) => {
    const reason = e.role && e.role !== role ? `${e.role} today` : ''
    return {
      id: e.staff_id,
      name: shortName(e.name),
      shiftType: e.shift_type,
      tone: toneOf(e),
      meta: timeSlot(e),
      disabled: !!reason,
      reason,
      section: reason ? 'Not available' : needsLicence ? 'Qualified' : 'On duty',
    }
  })
})
async function saveRole() {
  if (pickSaving.value) return
  pickSaving.value = true
  const role = pickRole.value
  const want = new Set(pickSelected.value)
  const have = new Set(onDuty.value.filter((e) => e.role === role).map((e) => e.staff_id))
  pickOpen.value = false
  try {
    for (const id of want) if (!have.has(id)) await actions.rosterPatch(id, { role })
    for (const id of have) if (!want.has(id)) await actions.rosterPatch(id, { role: null })
  } finally {
    pickSaving.value = false
  }
}

// ---- roster import ----
const impFile = ref(null) // an .xlsx File goes to the server as-is; anything else is read as text
async function preview() {
  impRes.value = (await (impFile.value ? actions.importPreviewFile(impFile.value) : actions.importPreview(impText.value))) || null
}
async function applyImport() {
  const result = await (impFile.value ? actions.importApplyFile(impFile.value) : actions.importApply(impText.value))
  if (result) {
    resetImport()
    importOpen.value = false
  }
}
function takeFile(file) {
  if (!file) return
  impRes.value = null
  if (file.name.toLowerCase().endsWith('.xlsx')) {
    impFile.value = file
    impText.value = ''
    preview()
    return
  }
  impFile.value = null
  impFileName.value = file.name
  const reader = new FileReader()
  reader.onload = () => {
    impText.value = String(reader.result || '')
    preview()
  }
  reader.onerror = () => toast('Could not read that file')
  reader.readAsText(file)
}
const impFileName = ref('')
const fileLabel = computed(() => impFile.value?.name || impFileName.value)
function onFile(event) {
  takeFile(event.target.files && event.target.files[0])
  event.target.value = '' // picking the same file again should still trigger a change
}
const dragging = ref(false)
function onDrop(event) {
  dragging.value = false
  takeFile(event.dataTransfer.files && event.dataTransfer.files[0])
}
function resetImport() {
  impFile.value = null
  impFileName.value = ''
  impText.value = ''
  impRes.value = null
}
const pasteOpen = ref(false)

// ---- roster template: the selected week is used only for the blank fallback ----
const weekStart = computed(() => {
  const [y, m, d] = state.date.split('-').map(Number)
  const day = new Date(Date.UTC(y, m - 1, d))
  day.setUTCDate(day.getUTCDate() - ((day.getUTCDay() + 6) % 7))
  return day
})
const downloading = ref(false)
async function downloadTemplate() {
  downloading.value = true
  try {
    const start = weekStart.value.toISOString().slice(0, 10)
    const { blob, filename } = await api.roster.template(state.shift, start)
    const url = URL.createObjectURL(blob)
    const link = document.createElement('a')
    link.href = url
    link.download = filename || `roster-${state.shift}-${start}.xlsx`
    link.click()
    setTimeout(() => URL.revokeObjectURL(url), 1000)
  } catch (error) {
    toast(error.message || 'Could not download the template')
  } finally {
    downloading.value = false
  }
}
</script>

<template>
  <h2 style="margin-top: 6px">Fixed all day</h2>
  <p class="muted" style="margin: 0 0 8px; font-size: 14px">Tap a role to choose who does it today.</p>
  <div class="fx">
    <button
      v-for="role in FIXED_ROLES"
      :key="role"
      :class="{ on: pickOpen && pickRole === role }"
      @click="openRole(role)"
    >
      <span v-if="holders(role).length" class="fxcount">{{ holders(role).length }}</span>
      <span>{{ role }}</span>
      <b :class="{ none: !holders(role).length }">{{ holders(role).length ? holders(role).join(', ') : 'Not set' }}</b>
      <small>{{ eligible(role).length }} {{ LICENCE_REQUIRED_ROLES.includes(role) ? 'qualified in' : 'on duty' }}</small>
    </button>
  </div>
  <PeoplePicker
    v-model:show="pickOpen"
    v-model="pickSelected"
    :title="`Who is ${pickRole} today?`"
    :options="pickOptions"
    :section-order="['Qualified', 'On duty', 'Not available']"
    confirm-text="Save"
    allow-empty
    :saving="pickSaving"
    @confirm="saveRole"
  >
    <template #empty>
      <p class="pp-none">
        {{
          onDuty.length && LICENCE_REQUIRED_ROLES.includes(pickRole)
            ? `Nobody on duty holds the ${QUAL_LABEL[pickRole] || pickRole}. Add it on their card below.`
            : 'Nobody is on duty yet. Import a roster or call someone in first.'
        }}
      </p>
    </template>
  </PeoplePicker>

  <div class="duty-heading">
    <h2>
      <button
        type="button"
        class="show-all-duty"
        :aria-pressed="current === 'every'"
        title="Show everyone on duty"
        @click="filter = 'every'; shiftOpen = false"
      >
        On duty today ({{ onDutyList.length }})
      </button>
    </h2>
    <button
      v-if="timeChips.length"
      class="shiftbtn"
      :aria-pressed="!!pickedTime"
      :aria-expanded="shiftOpen"
      aria-controls="shiftPanel"
      @click="shiftOpen = !shiftOpen"
    >
      {{ pickedTime ? `Shift: ${pickedTime[1]} (${groups[pickedTime[0]].length})` : 'Shift' }}
      <svg viewBox="0 0 24 24" aria-hidden="true" :class="{ up: shiftOpen }"><path d="M6 9l6 6 6-6" /></svg>
    </button>
  </div>
  <div v-if="shiftOpen && timeChips.length" id="shiftPanel" class="shiftpanel" role="group" aria-label="Filter by shift time">
    <button v-for="c in timeChips" :key="c[0]" class="chip" :aria-pressed="current === c[0]" @click="pickTime(c[0])">
      <i class="slotdot" :style="{ background: c[2] || 'var(--line)' }" aria-hidden="true"></i>{{ c[1] }} ({{ groups[c[0]].length }})
    </button>
  </div>
  <div class="chips" role="group" aria-label="Filter">
    <button v-for="c in otherChips" :key="c[0]" class="chip" :aria-pressed="current === c[0]" @click="filter = c[0]">
      {{ c[1] }} ({{ groups[c[0]].length }})
    </button>
  </div>
  <div style="height: 8px"></div>

  <div v-if="!onDutyList.length" class="empty">
    <p>Nobody is on duty yet today. Import a roster, or call someone in under Off today below.</p>
  </div>
  <div v-else-if="!visible.length" class="empty"><p>Nobody in this group.</p></div>
  <div v-else class="sc-group">
    <StaffCard v-for="e in visible" :key="e.staff_id" :person="e" />
  </div>

  <details class="blk offpanel" style="margin-top: 18px">
    <summary>Off today ({{ offDutyList.length }})</summary>
    <p v-if="!offDutyList.length" class="muted" style="margin: 0">Everyone on the team is on duty today.</p>
    <div v-else class="sc-group">
      <StaffCard v-for="e in offDutyList" :key="e.staff_id" :person="e" />
    </div>
  </details>

  <details class="blk rt" style="margin-top: 10px" :open="importOpen" @toggle="importOpen = $event.target.open">
    <summary>Import roster</summary>
    <p class="rt-lead">Check the dates, names and times before uploading. It goes into the <b>{{ SHIFT_NAME[state.shift] }}</b> shift.</p>

    <ol class="rt-steps">
      <li>
        <span class="rt-num">1</span>
        <div class="rt-body">
          <b>Download the template</b>
          <small>The last Excel roster imported without errors for this shift, including its dates and times. If none is saved, you’ll get a blank week.</small>
        </div>
        <button type="button" class="rt-dl" :disabled="downloading" @click="downloadTemplate">
          <svg viewBox="0 0 24 24" aria-hidden="true"><path d="M12 4v11M7 10l5 5 5-5M5 20h14" /></svg>
          {{ downloading ? 'Preparing...' : 'Template' }}
        </button>
      </li>
      <li>
        <span class="rt-num">2</span>
        <div class="rt-body">
          <b>Fill in Start and End</b>
          <small>Leave both blank for a day off. Write driver or truck in Note for licences.</small>
        </div>
      </li>
      <li>
        <span class="rt-num">3</span>
        <div class="rt-body"><b>Upload it</b></div>
      </li>
    </ol>

    <label
      class="rt-drop"
      :class="{ over: dragging, has: fileLabel }"
      @dragover.prevent="dragging = true"
      @dragleave="dragging = false"
      @drop.prevent="onDrop"
    >
      <input type="file" accept=".xlsx,.csv,.tsv,.txt" @change="onFile" />
      <svg viewBox="0 0 24 24" aria-hidden="true"><path d="M12 16V5M7 10l5-5 5 5M5 20h14" /></svg>
      <span v-if="fileLabel" class="rt-file">{{ fileLabel }}</span>
      <span v-else>Choose the filled-in .xlsx, or drop it here</span>
      <small v-if="fileLabel">Tap to choose another file</small>
    </label>

    <div v-if="impRes" class="rt-after">
    <div class="rt-result" :class="{ bad: !impRes.days }">
      <template v-if="impRes.days">
        <b>Ready to import</b>
        <span>
          {{ impRes.days }} day{{ impRes.days > 1 ? 's' : '' }} &middot; {{ impRes.people }} people<template v-if="impRes.new_people"> ({{ impRes.new_people }} new)</template>
          &middot; {{ impRes.shifts }} shifts
        </span>
        <small>This replaces the current roster from the first day in the file onward.</small>
      </template>
      <template v-else>
        <b>No shifts found</b>
        <small>Use the template above, and make sure each worked day has a Start and an End time.</small>
      </template>
      <small v-if="impRes.bad.length" class="rt-warn">
        Skipped {{ impRes.bad.length }} unreadable cell{{ impRes.bad.length > 1 ? 's' : '' }}, e.g. {{ impRes.bad.slice(0, 2).join('; ') }}
      </small>
    </div>

    <button v-if="impRes.days" type="button" class="btn rt-go" @click="applyImport">
      Import {{ impRes.shifts }} shifts
    </button>
    </div>

    <button type="button" class="rt-link" :aria-expanded="pasteOpen" @click="pasteOpen = !pasteOpen">
      {{ pasteOpen ? 'Hide paste box' : 'Or paste from Excel instead' }}
    </button>
    <div v-if="pasteOpen" class="rt-paste">
      <textarea
        id="impTxt"
        v-model="impText"
        aria-label="Roster text"
        placeholder="Copy the rows from Excel, including the header, and paste here"
        @input="impRes = null; impFile = null; impFileName = ''"
      ></textarea>
      <button type="button" class="btn2" :disabled="!impText.trim()" @click="preview">Check pasted roster</button>
    </div>
  </details>
</template>

<style scoped>
.duty-heading {
  display: flex;
  align-items: center;
  gap: 8px;
  margin: 18px 0 8px;
}
.duty-heading h2 {
  margin: 0;
  line-height: 1.15;
  text-wrap: balance;
}
.show-all-duty {
  min-height: 40px;
  padding: 0;
  border: 0;
  background: transparent;
  text-align: left;
  font: inherit;
}
.show-all-duty[aria-pressed="true"] {
  color: var(--info);
}
.show-all-duty:hover,
.show-all-duty:focus-visible {
  text-decoration: underline;
  text-underline-offset: 4px;
}
.duty-heading .shiftbtn {
  margin-left: auto;
}
@media (max-width: 420px) {
  .duty-heading .shiftbtn {
    padding-inline: 9px;
    font-size: 14px;
    gap: 4px;
  }
}
.shiftbtn {
  flex: none;
  min-height: 40px;
  padding: 0 14px;
  border: 0;
  background: transparent;
  color: var(--ink);
  font-weight: 500;
  display: inline-flex;
  align-items: center;
  gap: 6px;
  font-variant-numeric: tabular-nums;
}
.shiftbtn svg {
  width: 16px;
  height: 16px;
  transition: transform 0.15s;
}
.shiftbtn svg.up {
  transform: rotate(180deg);
}
.shiftpanel {
  display: flex;
  flex-wrap: wrap;
  gap: 8px;
  margin-bottom: 8px;
  padding: 10px;
  border: 1px solid var(--line);
  border-radius: 13px;
  background: var(--surface);
}
.shiftpanel .chip {
  display: inline-flex;
  align-items: center;
  gap: 8px;
  font-variant-numeric: tabular-nums;
}
.slotdot {
  width: 10px;
  height: 10px;
  border-radius: 50%;
}
.rt-lead {
  margin: 0 0 14px;
  font-size: 14px;
  color: var(--muted);
}
.rt-steps {
  list-style: none;
  margin: 0 0 12px;
  padding: 0;
  display: flex;
  flex-direction: column;
  gap: 12px;
}
.rt-steps li {
  display: flex;
  align-items: center;
  gap: 12px;
}
.rt-num {
  flex: none;
  width: 26px;
  height: 26px;
  border-radius: 50%;
  display: inline-flex;
  align-items: center;
  justify-content: center;
  font-size: 13px;
  font-weight: 700;
  background: color-mix(in srgb, var(--accent) 16%, transparent);
  color: var(--accent);
}
.rt-body {
  flex: 1;
  min-width: 0;
  display: flex;
  flex-direction: column;
}
.rt-body b {
  font-size: 15px;
  font-weight: 600;
}
.rt-body small {
  font-size: 13px;
  color: var(--muted);
}
svg {
  fill: none;
  stroke: currentColor;
  stroke-width: 2;
  stroke-linecap: round;
  stroke-linejoin: round;
}
.rt-dl {
  flex: none;
  display: inline-flex;
  align-items: center;
  gap: 6px;
  height: 38px;
  padding: 0 14px 0 12px;
  border-radius: 10px;
  border: 1px solid color-mix(in srgb, var(--accent) 55%, transparent);
  background: color-mix(in srgb, var(--accent) 10%, transparent);
  color: var(--accent);
  font: inherit;
  font-size: 14px;
  font-weight: 700;
  cursor: pointer;
}
.rt-dl svg {
  width: 17px;
  height: 17px;
}
.rt-dl:disabled {
  opacity: 0.6;
  cursor: default;
}
.rt-drop {
  position: relative;
  display: flex;
  flex-direction: column;
  align-items: center;
  justify-content: center;
  gap: 4px;
  min-height: 96px;
  margin-left: 38px;
  padding: 14px;
  border: 1.5px dashed var(--line);
  border-radius: 12px;
  background: var(--bg);
  color: var(--muted);
  font-size: 14px;
  text-align: center;
  cursor: pointer;
  transition: border-color 0.15s, background 0.15s;
}
.rt-drop:hover,
.rt-drop.over {
  border-color: var(--accent);
  background: color-mix(in srgb, var(--accent) 6%, var(--bg));
}
.rt-drop.has {
  border-style: solid;
}
.rt-drop input {
  position: absolute;
  width: 1px;
  height: 1px;
  opacity: 0;
  overflow: hidden;
}
.rt-drop svg {
  width: 22px;
  height: 22px;
}
.rt-file {
  color: var(--ink);
  font-weight: 600;
  overflow-wrap: anywhere;
}
.rt-drop small {
  font-size: 12px;
}
/* result + Import button share one indented column, so the button can't run past the card */
.rt-after {
  display: flex;
  flex-direction: column;
  gap: 10px;
  margin: 10px 0 0 38px;
}
.rt-result {
  display: flex;
  flex-direction: column;
  gap: 2px;
  padding: 10px 12px;
  border-radius: 10px;
  border: 1px solid color-mix(in srgb, var(--ok) 40%, transparent);
  background: color-mix(in srgb, var(--ok) 10%, transparent);
  font-size: 14px;
}
.rt-result b {
  color: var(--ok);
}
.rt-result.bad {
  border-color: color-mix(in srgb, var(--warn) 40%, transparent);
  background: color-mix(in srgb, var(--warn) 10%, transparent);
}
.rt-result.bad b {
  color: var(--warn);
}
.rt-result small {
  font-size: 13px;
  color: var(--muted);
}
.rt-result .rt-warn {
  color: var(--warn);
}
.rt-go {
  width: 100%;
}
.rt-link {
  display: block;
  margin: 12px 0 0 38px;
  padding: 0;
  border: 0;
  background: none;
  color: var(--muted);
  font: inherit;
  font-size: 13px;
  text-decoration: underline;
  text-underline-offset: 3px;
  cursor: pointer;
}
.rt-paste {
  display: flex;
  flex-direction: column;
  gap: 8px;
  margin: 8px 0 0 38px;
}
@media (max-width: 400px) {
  .rt-drop,
  .rt-after,
  .rt-link,
  .rt-paste {
    margin-left: 0;
  }
}
</style>
