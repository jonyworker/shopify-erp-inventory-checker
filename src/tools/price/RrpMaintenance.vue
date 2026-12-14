<script setup>
import { computed, nextTick, onMounted, onUnmounted, ref } from 'vue'
import { supabase } from '@/lib/supabaseClient'
import { rrpReleaseSignal } from '@/stores/rrpNoticeState'
import { usePermission } from '@/composables/usePermission'
import { WHOLESALE_RATES, calculatedWholesale, checkRrpRows, effectiveRetail, exportRrpWorkbook, isPendingRrpProduct, normalizeCode, readRrpWorkbook, wholesaleRatesFor } from '@/utils/rrpMaintenance'

const { can } = usePermission()
const editable = computed(() => can('rrpMaintenance.edit'))
const editMode = ref(false)
const editing = computed(() => editable.value && editMode.value)
const exportable = computed(() => can('rrpMaintenance.export'))
const rows = ref([])
const version = ref(0)
const drafts = ref({})
const wholesaleRules = ref({})
const wholesaleDrafts = ref({})
const pendingRuleCount = computed(() => Object.keys(wholesaleDrafts.value).length)
const pendingCount = computed(() => staged.value.length + pendingRuleCount.value)
const effectiveRules = computed(() => editing.value || editable.value
  ? { ...wholesaleRules.value, ...wholesaleDrafts.value } : wholesaleRules.value)

function toggleWholesaleRate(rate) {
  const key = normalizeCode(brand.value)
  if (!editing.value || !key) return
  const rates = new Set(wholesaleRatesFor(effectiveRules.value, key))
  if (rates.has(rate)) rates.delete(rate)
  else rates.add(rate)
  const next = [...rates].sort((a, b) => a - b)
  if (JSON.stringify(wholesaleRatesFor(wholesaleRules.value, key)) === JSON.stringify(next)) delete wholesaleDrafts.value[key]
  else wholesaleDrafts.value[key] = next
}

const NEW_BRAND = '__new_brand__'
const newProduct = ref(null)
const newProductForm = ref(null)
const newProductError = ref('')
const busy = ref(false)
const ready = ref(false)
const message = ref('')
const brand = ref('')
const keyword = ref('')
const status = ref('')
const tableViewport = ref(null)
const scrollTop = ref(0)
const ROW_HEIGHT = 72
const WINDOW_ROWS = 20
const OVERSCAN = 5
const preview = ref(false)
const importResult = ref(null)
const importSheetMenu = ref(null)

function closeSheetMenuOnOutsideClick(event) {
  const menu = importSheetMenu.value
  if (menu?.open && !menu.contains(event.target)) menu.open = false
}

function closeSheetMenuOnEscape(event) {
  const menu = importSheetMenu.value
  if (!menu?.open) return
  event.preventDefault()
  menu.open = false
  menu.querySelector('summary')?.focus()
}

const importedDraftIds = ref([])
const importedDraftCount = computed(() => importedDraftIds.value.filter(id => drafts.value[id]).length)
const issues = ref([])
const selectedImportSheets = ref([])
const importSheets = computed(() => [...new Set(Object.values(importResult.value?.sources ?? {}))])
const importRows = computed(() => {
  const result = importResult.value
  if (!result) return []
  const selected = new Set(selectedImportSheets.value)
  return result.rows.filter(row => selected.has(result.sources[row.id]))
})
const pendingImportCount = computed(() => importRows.value.filter(isPendingRrpProduct).length)
const original = computed(() => new Map(rows.value.map(row => [row.id, row])))
const staged = computed(() => Object.values(drafts.value))
const allRows = computed(() => [
  ...rows.value.map(row => drafts.value[row.id] ?? row),
  ...staged.value.filter(row => !original.value.has(row.id))
])
const validation = computed(() => checkRrpRows(allRows.value))
function brandLabel({ brand, category }) {
  return brand === 'Magpul' && /^(ACC|EDC)$/.test(category) ? `Magpul (${category})` : brand
}

function brandFields(label, row) {
  const magpul = /^Magpul\s*\((ACC|EDC)\)$/i.exec(label)
  if (magpul) return { brand: 'Magpul', category: magpul[1].toUpperCase() }
  return { brand: label, category: label === row?.brand && brandLabel(row) === label ? row.category : '' }
}

const brands = computed(() => [...new Set(allRows.value.map(brandLabel).filter(Boolean))].sort())
const brandOptions = computed(() => ['', ...brands.value])
function selectBrand(name) {
  brand.value = name
  scrollToRow(0)
}

const sortableFields = new Set(['item', 'sku'])
const codeCollator = new Intl.Collator('en', { numeric: true, sensitivity: 'base' })
const sortKey = ref('item')
const sortOrder = ref('ascending')

function toggleSort(key) {
  sortOrder.value = sortKey.value === key && sortOrder.value === 'ascending' ? 'descending' : 'ascending'
  sortKey.value = key
  scrollToRow(0)
}

const visible = computed(() => {
  const query = normalizeCode(keyword.value)
  const filtered = allRows.value.filter(row =>
      (!brand.value || brandLabel(row) === brand.value) &&
      (editing.value ? !status.value || row.status === status.value : row.status === 'active') &&
      (!query || [row.item, row.sku, row.description, brandLabel(row)].some(value => normalizeCode(value).includes(query))))
  const key = sortKey.value
  if (!key) return filtered

  const direction = sortOrder.value === 'ascending' ? 1 : -1
  return filtered.sort((left, right) => {
    const a = normalizeCode(left[key])
    const b = normalizeCode(right[key])
    if (!a || !b) return Number(!a) - Number(!b)
    return direction * codeCollator.compare(a, b)
  })
})
const windowStart = computed(() => Math.min(
    Math.max(0, Math.floor(scrollTop.value / ROW_HEIGHT) - OVERSCAN),
    Math.max(0, visible.value.length - WINDOW_ROWS)
))
const windowEnd = computed(() => Math.min(windowStart.value + WINDOW_ROWS, visible.value.length))
const windowRows = computed(() => visible.value.slice(windowStart.value, windowEnd.value))

function syncTableScroll(event) {
  const viewport = event.currentTarget
  const firstVisible = Math.floor(viewport.scrollTop / ROW_HEIGHT)
  const nextStart = Math.min(
      Math.max(0, firstVisible - OVERSCAN),
      Math.max(0, visible.value.length - WINDOW_ROWS)
  )
  const focused = viewport.ownerDocument.activeElement
  const rowIndex = focused?.closest('[data-row-index]')?.dataset.rowIndex
  if (rowIndex !== undefined && (Number(rowIndex) < nextStart || Number(rowIndex) >= nextStart + WINDOW_ROWS)) {
    // Trigger the cell change handler before a focused draft input is unmounted.
    focused.blur()
  }
  scrollTop.value = viewport.scrollTop
}

function scrollToRow(index) {
  const viewport = tableViewport.value
  if (!viewport) return
  viewport.scrollTop = Math.max(0, index) * ROW_HEIGHT
  scrollTop.value = viewport.scrollTop
}

const columnWidths = {
  brand: '104px',
  item: '136px',
  sku: '156px',
  description: '250px',
  retail: '120px',
  clearance: '112px',
  effectiveRetail: '112px',
  status: '180px'
}

const brandKey = computed(() => normalizeCode(brand.value))
const showRateEditor = computed(() => editing.value && Boolean(brandKey.value))
const displayedRates = computed(() => {
  if (showRateEditor.value) return WHOLESALE_RATES
  if (brandKey.value) return wholesaleRatesFor(effectiveRules.value, brandKey.value)
  return WHOLESALE_RATES.filter(rate =>
    brands.value.some(name => wholesaleRatesFor(effectiveRules.value, name).includes(rate)))
})
const fields = computed(() => [
  ...(editing.value || !brand.value ? [['brand', '品牌']] : []),
  ['item', 'Item'], ['sku', 'SKU'], ['description', '商品描述'],
  ...(editing.value ? [['retail', '原始零售價'], ['clearance', '出清價']] : []),
  ...displayedRates.value.map(rate => [rate, `批發價 ${rate}%`])
])
const tableMinimumWidth = computed(() => (editing.value ? 1280 : 880) +
  136 * displayedRates.value.length)

function rateAmount(row, rate) {
  const enabled = wholesaleRatesFor(effectiveRules.value, row.brand).includes(rate)
  return enabled || showRateEditor.value ? calculatedWholesale(row, rate) : null
}

function previousRateAmount(row, rate) {
  if (!row) return null
  const rules = wholesaleRatesFor(wholesaleRules.value, row.brand)
  return rules.includes(rate) ? calculatedWholesale(row, rate) : null
}

const wholesalePricePreview = computed(() => allRows.value.flatMap(row => {
  const key = normalizeCode(row.brand)
  if (!(key in wholesaleDrafts.value) && !drafts.value[row.id]) return []
  const rates = wholesaleRatesFor(effectiveRules.value, key)
  return WHOLESALE_RATES.flatMap(rate => {
    const before = previousRateAmount(original.value.get(row.id), rate) ?? null
    const after = rates.includes(rate) ? calculatedWholesale(row, rate) : null
    return before === after ? [] : [{ id: row.id, name: row.item || row.sku, brand: row.brand, rate, before, after }]
  })
}))
const newProductFields = [
  ['item', 'Item'], ['sku', 'SKU'], ['description', '商品描述'],
  ['retail', '原始零售價'], ['clearance', '出清價']
]
const priceFields = new Set(['retail', 'clearance'])
const duplicateMatch = computed(() => {
  const byItem = new Map()
  const bySku = new Map()
  for (const row of allRows.value) {
    const item = normalizeCode(row.item)
    const sku = normalizeCode(row.sku)
    if (item) byItem.set(item, [...(byItem.get(item) ?? []), row])
    const key = JSON.stringify([normalizeCode(row.brand), sku])
    if (sku) bySku.set(key, [...(bySku.get(key) ?? []), row])
  }
  const matches = new Map()
  for (const row of staged.value) {
    const item = byItem.get(normalizeCode(row.item))?.find(other => other.id !== row.id)
    const sku = bySku.get(JSON.stringify([normalizeCode(row.brand), normalizeCode(row.sku)]))?.find(other => other.id !== row.id)
    if (item || sku) matches.set(row.id, { row: item || sku, exact: Boolean(item) })
  }
  return matches
})
function findDuplicate(match) {
  brand.value = ''
  status.value = ''
  keyword.value = match.exact ? match.row.item : match.row.sku
  scrollToRow(0)
}
const statusLabels = { active: '顯示', hidden: '隱藏', archived: '封存' }
const number = value => value == null ? '—' : value.toLocaleString('zh-TW')

async function request(action) {
  busy.value = true
  message.value = ''
  try { await action() }
  catch (error) { message.value = error.message || '操作失敗' }
  finally { busy.value = false }
}

async function fetchRows() {
  const { data, error } = await supabase.rpc('pts_rrp_list')
  if (error) throw error
  rows.value = data.rows
  wholesaleRules.value = data.wholesaleRules ?? {}
  version.value = data.version
  ready.value = true
}

function edit(row, key, value) {
  const next = key === 'brand' ? { ...row, ...brandFields(value, row) } : { ...row, [key]: value }
  const saved = original.value.get(row.id)
  if (saved && Object.keys(next).every(field => next[field] === saved[field])) {
    delete drafts.value[row.id]
  } else {
    drafts.value[row.id] = next
  }
}

function changeCell(row, key, event) {
  const value = event.target.value.trim()
  edit(row, key, priceFields.has(key) ? (value === '' ? null : Number(value)) : value)
}

async function add() {
  if (!editable.value) return
  newProduct.value = { brand: brands.value.includes(brand.value) ? brand.value : '', customBrand: '',
    item: '', sku: '', description: '',
    retail: null, clearance: null }
  newProductError.value = ''
  await nextTick()
  newProductForm.value?.querySelector(newProduct.value?.brand ? '[name="item"]' : '[name="brand"]')?.focus()
}

async function changeNewProductBrand(event) {
  if (event.target.value !== NEW_BRAND) return
  await nextTick()
  newProductForm.value?.querySelector('[name="customBrand"]')?.focus()
}

async function stageNewProduct() {
  if (!editable.value || !newProduct.value) return
  const { brand: choice, customBrand, item, sku, description, retail, clearance } = newProduct.value
  const label = choice === NEW_BRAND ? customBrand.trim() : choice
  const existingBrand = brands.value.find(name => normalizeCode(name) === normalizeCode(label))
  const row = {
    ...brandFields(existingBrand ?? label),
    item: item.trim(), sku: sku.trim(), description: description.trim(),
    retail: retail === '' ? null : retail,
    clearance: clearance === '' ? null : clearance,
    status: 'active'
  }
  const { errors } = checkRrpRows([row])
  if (normalizeCode(row.item) && allRows.value.some(existing => normalizeCode(existing.item) === normalizeCode(row.item))) {
    errors.push(`Item ${row.item} 已存在，請修改品號或編輯既有商品。`)
  }
  if (errors.length) {
    newProductError.value = errors.join('。')
    return
  }

  const id = crypto.randomUUID()
  drafts.value[id] = { id, ...row }
  newProduct.value = null
  newProductError.value = ''
  editMode.value = true
  brand.value = brandLabel(row)
  keyword.value = ''
  status.value = ''
  const position = visible.value.findIndex(product => product.id === id)
  await nextTick()
  scrollToRow(position)
}

function removeDraft(row) {
  delete drafts.value[row.id]
}

async function inspectImport(event) {
  const file = event.target.files[0]
  event.target.value = ''
  if (!file) return
  await request(async () => {
    importResult.value = readRrpWorkbook(await file.arrayBuffer())
    issues.value = importResult.value.issues
    selectedImportSheets.value = []

  })
}

function cancelImport() {
  importResult.value = null
  selectedImportSheets.value = []
  issues.value = []
}

function undoStagedImport() {
  if (!editable.value || busy.value) return
  for (const id of importedDraftIds.value) delete drafts.value[id]
  importedDraftIds.value = []
  cancelImport()
  message.value = ''
  if (!staged.value.length) preview.value = false
  if (brand.value && !brands.value.includes(brand.value)) brand.value = ''
  scrollToRow(0)
}

function stageImport() {
  if (!editable.value || busy.value || !importRows.value.length) return
  const batch = importRows.value
  importedDraftIds.value = batch.map(row => row.id)
  for (const row of batch) drafts.value[row.id] = row
  importResult.value = null
  brand.value = ''
  status.value = ''
  keyword.value = ''
  scrollToRow(0)
}

function reloadKeepingDrafts() {
  return request(async () => {
    const before = original.value
    const { data, error } = await supabase.rpc('pts_rrp_list')
    if (error) throw error
    const incoming = new Map(data.rows.map(row => [row.id, row]))
    const conflicts = staged.value.filter(row => {
      const previous = before.get(row.id)
      const latest = incoming.get(row.id)
      return previous && (!latest || Object.keys(previous).some(key => previous[key] !== latest[key]))
    })
    if (conflicts.length) {
      throw new Error(`這些草稿與新版衝突，請先記下變更並逐列還原草稿：${conflicts.map(row => row.item || row.sku).join('、')}`)
    }
    const nextRules = data.wholesaleRules ?? {}
    if (Object.keys(wholesaleDrafts.value).some(key =>
      JSON.stringify(nextRules[key]) !== JSON.stringify(wholesaleRules.value[key]))) {
      throw new Error('這個品牌的批發欄位已更新。請先撤銷批發欄位變更，再重新載入。')
    }
    rows.value = data.rows
    wholesaleRules.value = nextRules
    version.value = data.version
  })
}

async function publish() {
  if (!pendingCount.value || validation.value.errors.length) return
  await request(async () => {
    const { error } = await supabase.rpc('pts_rrp_publish_with_rules', {
      p_version: version.value, p_rows: staged.value, p_rules: wholesaleDrafts.value
    })
    if (error) throw error
    drafts.value = {}
    wholesaleDrafts.value = {}
    importedDraftIds.value = []
    cancelImport()
    preview.value = false
    rrpReleaseSignal.value++
    ready.value = false
    await fetchRows()
  })
}

function downloadChanges() {
  return request(async () => {
    const { data, error } = await supabase.rpc('pts_rrp_latest_changes')
    if (error) throw error
    const changes = data.changes.map(({ before, after }) => ({
      品牌: after.brand, 分類: after.category, Item: after.item, SKU: after.sku,
      商品描述: after.description, 原始零售價: after.retail, 出清價: after.clearance,
      舊零售價: before ? effectiveRetail(before) : null, 新零售價: effectiveRetail(after),
      原狀態: before ? statusLabels[before.status] : '', 新狀態: statusLabels[after.status],
      發佈時間: data.publishedAt
    }))
    for (const [name, rule] of Object.entries(data.wholesaleRuleChanges ?? {})) {
      changes.push({
        品牌: brands.value.find(brand => normalizeCode(brand) === name) || name,
        舊批發折數: (rule.before ?? WHOLESALE_RATES).map(rate => rate + '%').join('、') || '隱藏',
        新批發折數: rule.after?.map(rate => rate + '%').join('、') || '隱藏',
        發佈時間: data.publishedAt
      })
    }
    exportRrpWorkbook(data, changes)
  })
}

function download() {
  return request(async () => {
    const { data, error } = await supabase.rpc('pts_rrp_list', { p_for_export: true })
    if (error) throw error
    exportRrpWorkbook(data, undefined, true)
  })
}

onMounted(() => {
  document.addEventListener('pointerdown', closeSheetMenuOnOutsideClick, true)
  request(fetchRows)
})
onUnmounted(() => document.removeEventListener('pointerdown', closeSheetMenuOnOutsideClick, true))
</script>

<template>
  <section class="space-y-4">
    <header class="mb-8 flex flex-wrap items-end justify-between gap-4">
      <div>
        <p class="text-xs font-bold uppercase tracking-[0.2em] text-slate-400">PRICE</p>
        <h1 class="mt-2 text-2xl font-bold tracking-tight text-slate-950 md:text-3xl">RRP 價格維護</h1>
        <p v-if="ready" class="mt-2 text-sm leading-6 text-slate-500">已發佈版本 {{ version || '尚無' }}</p>
      </div>
      <div class="flex flex-wrap items-center gap-3">
        <label v-if="editable && ready && !staged.length" class="rrp-button cursor-pointer focus-within:ring-2 focus-within:ring-slate-400">
          試匯 Excel
          <input class="sr-only" type="file" accept=".xlsx,.xls" :disabled="busy" @change="inspectImport">
        </label>
        <button v-if="exportable" class="rrp-button" :disabled="busy || !ready" @click="download">匯出 Excel</button>
        <button v-if="exportable && editable && version" class="rrp-button" :disabled="busy" @click="downloadChanges">匯出最近變更</button>
        <button v-if="editable" class="rrp-primary" :disabled="busy || !pendingCount" @click="preview = !preview">
          {{ preview ? '關閉預覽' : '預覽變更' }}（{{ pendingCount }}）
        </button>
      </div>
    </header>
    <p v-if="message" role="alert" class="rounded-2xl border border-rose-200 bg-rose-50 p-4 text-sm text-rose-700">{{ message }}</p>
    <div v-if="message && ready && pendingCount" class="flex gap-2">
      <button class="rrp-button" @click="reloadKeepingDrafts">重新載入並保留未衝突草稿</button>
    </div>
    <button v-if="!ready && !busy" class="rrp-button" @click="request(fetchRows)">重新載入</button>
    <p v-if="busy" role="status" class="text-sm text-slate-600">處理中…</p>
    <details v-if="issues.length" class="rounded-2xl border border-amber-200 bg-amber-50 p-4 text-sm text-amber-800">
      <summary>匯入時有 {{ issues.length }} 項需人工確認</summary>
      <ul class="mt-2 max-h-56 overflow-auto text-sm"><li v-for="issue in issues" :key="issue">{{ issue }}</li></ul>
    </details>
    <div v-if="importResult" class="rrp-card flex flex-col gap-3 px-4 py-3 lg:flex-row lg:items-center lg:justify-between">
      <div class="flex flex-wrap items-center gap-3">
        <details ref="importSheetMenu" class="group relative" @keydown.esc="closeSheetMenuOnEscape">
          <summary class="rrp-button flex cursor-pointer list-none items-center gap-2 [&::-webkit-details-marker]:hidden">
            選擇工作表（{{ selectedImportSheets.length }}／{{ importSheets.length }}）
            <span aria-hidden="true" class="mb-1 h-1.5 w-1.5 rotate-45 border-b border-r border-current group-open:rotate-[225deg]"></span>
          </summary>
          <div class="rrp-card absolute left-0 z-30 mt-2 w-64 max-w-[calc(100vw-4rem)] p-3">
            <div class="mb-2 flex gap-3 text-sm">
              <button type="button" class="underline" @click="selectedImportSheets = [...importSheets]">全選</button>
              <button type="button" class="underline" @click="selectedImportSheets = []">清除</button>
            </div>
            <div class="max-h-64 space-y-1 overflow-y-auto">
              <label v-for="name in importSheets" :key="name" class="flex cursor-pointer items-center gap-2 rounded px-2 py-1.5 text-sm hover:bg-slate-50">
                <input v-model="selectedImportSheets" type="checkbox" :value="name">
                <span>{{ name }}</span>
              </label>
            </div>
          </div>
        </details>
        <span role="status" class="text-sm text-slate-600">已選 {{ importRows.length }} 筆<span v-if="pendingImportCount">，含 {{ pendingImportCount }} 筆待建檔品號（隱藏）</span></span>
      </div>
      <div class="flex flex-wrap items-center gap-2 lg:shrink-0">
        <button type="button" class="rrp-button" :disabled="busy" @click="cancelImport">取消試匯</button>
        <button type="button" class="rrp-primary" :disabled="busy || !importRows.length" @click="stageImport">加入草稿</button>
      </div>
    </div>
    <div v-if="editable && importedDraftCount" class="rrp-card flex flex-wrap items-center justify-between gap-3 p-4">
      <span class="text-sm text-slate-600">本次匯入有 {{ importedDraftCount }} 筆待發佈</span>
      <button type="button" class="rrp-button" :disabled="busy" @click="undoStagedImport">撤銷本次匯入</button>
    </div>
    <div v-if="staged.length && (validation.errors.length || validation.warnings.length)" role="status" class="rounded-2xl border border-amber-200 bg-amber-50 p-4 text-sm text-amber-800">
      <details open>
        <summary>{{ validation.errors.length }} 項阻止發佈，{{ validation.warnings.length }} 項疑似重複</summary>
        <ul class="mt-2 max-h-32 overflow-auto text-sm">
          <li v-for="(issue, index) in [...validation.errors, ...validation.warnings]" :key="index">{{ issue }}</li>
        </ul>
      </details>
    </div>
    <fieldset v-if="ready" :disabled="busy" class="space-y-3">
      <section v-if="preview && pendingCount" class="rrp-card space-y-4 p-5">
        <div class="flex items-center justify-between gap-2">
          <h2 class="text-lg font-semibold text-slate-900">發佈預覽</h2>
          <button class="rrp-primary" :disabled="validation.errors.length > 0" @click="publish">確認發佈</button>
        </div>
        <div v-if="pendingRuleCount" class="space-y-1 text-sm">
          <div v-for="(rates, name) in wholesaleDrafts" :key="name" class="flex flex-wrap items-center gap-3">
            <span>{{ brands.find(brand => normalizeCode(brand) === name) || name }} · {{ rates.length ? rates.map(rate => rate + '%').join('、') : '隱藏批發價' }}</span>
            <button type="button" class="underline" @click="delete wholesaleDrafts[name]">撤銷設定</button>
          </div>
        </div>
        <details v-if="wholesalePricePreview.length" open class="text-sm">
          <summary>批發價差異（{{ wholesalePricePreview.length }}）</summary>
          <ul class="mt-2 max-h-52 overflow-auto">
            <li v-for="change in wholesalePricePreview" :key="`${change.id}-${change.rate}`" class="border-t py-2">
              {{ change.brand }} {{ change.name }} · {{ change.rate }}% · {{ number(change.before) }} → {{ number(change.after) }}
            </li>
          </ul>
        </details>
        <ul class="max-h-52 overflow-auto text-sm">
          <li v-for="row in staged" :key="row.id" class="border-t py-2">
            {{ brandLabel(row) }} {{ row.item || row.sku }} {{ row.description }}
            ｜零售價 {{ number(original.has(row.id) ? effectiveRetail(original.get(row.id)) : null) }} → {{ number(effectiveRetail(row)) }}
            ｜{{ isPendingRrpProduct(row) ? '待建檔・隱藏' : statusLabels[row.status] }}
          </li>
        </ul>
      </section>
      <div class="grid items-start gap-4 xl:grid-cols-[10rem_minmax(0,1fr)]">
        <aside aria-label="品牌篩選" class="rrp-card hidden p-3 xl:block">
          <h2 class="mb-2 px-2 py-1 text-base font-semibold text-slate-900">品牌</h2>
          <ul class="max-h-[65vh] space-y-1 overflow-y-auto">
            <li v-for="name in brandOptions" :key="name">
              <button type="button" :aria-pressed="brand === name"
                      class="w-full break-words rounded-xl px-3 py-2 text-left text-sm transition focus-visible:outline focus-visible:outline-2 focus-visible:outline-slate-500"
                      :class="brand === name ? 'bg-slate-900 font-semibold text-white' : 'text-slate-700 hover:bg-slate-100'"
                      @click="selectBrand(name)">
                {{ name || '全部品牌' }}
              </button>
            </li>
          </ul>
        </aside>
        <div class="min-w-0 space-y-3">
          <div class="flex flex-wrap items-center gap-3">
            <select :value="brand" aria-label="品牌" class="rrp-control xl:hidden" @change="selectBrand($event.target.value)">
              <option value="">全部品牌</option><option v-for="name in brands" :key="name">{{ name }}</option>
            </select>
            <input v-model="keyword" class="rrp-control min-w-0 flex-1 sm:min-w-56" placeholder="搜尋 Item、SKU、商品或品牌" aria-label="搜尋商品" @input="scrollToRow(0)">
            <select v-if="editing" v-model="status" aria-label="狀態" class="rrp-control" @change="scrollToRow(0)">
              <option value="">全部狀態</option><option v-for="(label, key) in statusLabels" :key="key" :value="key">{{ label }}</option>
            </select>
            <button v-if="editable" type="button" class="rrp-button" @click="editMode = !editMode">
              {{ editing ? '返回檢視' : '切換至編輯' }}
            </button>
            <button v-if="editable" type="button" class="rrp-button" :disabled="!!newProduct" @click="add">＋ 新增商品</button>
          </div>
          <form v-if="editable && newProduct" ref="newProductForm"
                class="rrp-card space-y-4 p-5" @submit.prevent="stageNewProduct">
            <h2 class="text-lg font-semibold text-slate-900">新增商品</h2>
            <p class="text-sm text-slate-600">品牌、商品描述、原始零售價必填。Item 與 SKU 至少填一項。</p>
            <div class="grid gap-3 sm:grid-cols-2">
              <div class="space-y-2">
                <label class="block space-y-1 text-sm">
                  <span class="block">品牌</span>
                  <select v-model="newProduct.brand" name="brand" required class="rrp-control w-full"
                          @change="changeNewProductBrand">
                    <option value="" disabled>請選擇品牌</option>
                    <option v-for="name in brands" :key="name" :value="name">{{ name }}</option>
                    <option :value="NEW_BRAND">＋ 新增其他品牌</option>
                  </select>
                </label>
                <label v-if="newProduct.brand === NEW_BRAND" class="block space-y-1 text-sm">
                  <span class="block">新品牌名稱</span>
                  <input v-model="newProduct.customBrand" name="customBrand" required class="rrp-control w-full">
                </label>
              </div>
              <label v-for="[key, label] in newProductFields" :key="key" class="space-y-1 text-sm">
                <span class="block">{{ label }}</span>
                <input v-model="newProduct[key]" :name="key" :type="priceFields.has(key) ? 'number' : 'text'"
                       :min="priceFields.has(key) ? 1 : undefined" :max="priceFields.has(key) ? 2147483647 : undefined"
                       :required="key === 'description' || key === 'retail'" class="rrp-control w-full">
              </label>
            </div>
            <p v-if="newProductError" role="alert" class="text-sm text-red-700">{{ newProductError }}</p>
            <div class="flex gap-2">
              <button type="submit" class="rrp-primary">加入草稿</button>
              <button type="button" class="rrp-button" @click="newProduct = null">取消</button>
            </div>
          </form>
          <div ref="tableViewport" class="rrp-card max-h-[65vh] overflow-auto"
            role="region" aria-label="RRP 商品表格" tabindex="0" @scroll.passive="syncTableScroll">
            <table class="w-full table-fixed border-separate border-spacing-0 text-left text-sm" :aria-rowcount="visible.length + 1" :style="{ minWidth: tableMinimumWidth + 'px' }">
              <colgroup>
                <col v-for="[key] in fields" :key="key" :style="{ width: typeof key === 'number' ? '136px' : columnWidths[key] }">
                <col :style="{ width: columnWidths.effectiveRetail }">
                <col v-if="editing" :style="{ width: columnWidths.status }">
              </colgroup>
              <thead class="sticky top-0 z-10 bg-slate-50 text-slate-700">
                <tr>
                  <th v-for="[key, label] in fields" :key="key" scope="col" class="px-4 py-3" :class="{ 'text-right whitespace-nowrap': priceFields.has(key) || typeof key === 'number' }"
                    :aria-sort="sortKey === key ? sortOrder : undefined">
                  <button v-if="sortableFields.has(key)" type="button"
                          class="inline-flex items-center gap-1 whitespace-nowrap rounded hover:text-slate-950 focus-visible:outline focus-visible:outline-2 focus-visible:outline-slate-500"
                          @click="toggleSort(key)">
                    {{ label }}
                    <span aria-hidden="true" :class="sortKey === key ? 'text-slate-950' : 'text-slate-500'">
                        {{ sortKey !== key ? '↕︎' : sortOrder === 'ascending' ? '↑' : '↓' }}
                      </span>
                    </button>
                    <template v-else>
                      {{ label }}
                      <button v-if="showRateEditor && typeof key === 'number'" type="button"
                        class="ml-1 inline-flex rounded p-1 align-middle hover:bg-slate-200 focus-visible:outline"
                        :aria-label="`顯示 ${key}% 批發價`" :aria-pressed="wholesaleRatesFor(effectiveRules, brandKey).includes(key)"
                        @click="toggleWholesaleRate(key)">
                        <svg class="h-4 w-4" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.7" aria-hidden="true">
                          <path d="M2 12s3.6-6 10-6 10 6 10 6-3.6 6-10 6S2 12 2 12Z"/>
                          <circle cx="12" cy="12" r="2.5"/>
                          <path v-if="!wholesaleRatesFor(effectiveRules, brandKey).includes(key)" d="m3 3 18 18"/>
                        </svg>
                      </button>
                    </template>
                  </th>
                  <th scope="col" class="whitespace-nowrap px-4 py-3 text-right">零售價</th>
                  <th v-if="editing" scope="col" class="px-4 py-3">狀態</th>
                </tr>
              </thead>
              <tbody>
              <tr v-if="windowStart" aria-hidden="true">
                <td :colspan="fields.length + (editing ? 2 : 1)" class="p-0" :style="{ height: windowStart * ROW_HEIGHT + 'px' }"></td>
              </tr>
              <tr v-for="(row, index) in windowRows" :key="row.id"
                  :data-row-index="windowStart + index" :aria-rowindex="windowStart + index + 2"
                  :style="{ height: ROW_HEIGHT + 'px' }" :class="drafts[row.id] ? 'bg-amber-50' : 'hover:bg-slate-50'">
                  <td v-for="[key, label] in fields" :key="key" class="border-t border-slate-100 px-4 py-1" :class="{ 'text-right tabular-nums': priceFields.has(key) || typeof key === 'number' }">
                    <span v-if="typeof key === 'number'" class="whitespace-nowrap">{{ number(rateAmount(row, key)) }}</span>
                    <input v-else-if="editing" :value="key === 'brand' ? brandLabel(row) : row[key]" :aria-label="label"
                      :title="String((key === 'brand' ? brandLabel(row) : row[key]) ?? '')"
                      :placeholder="key === 'clearance' ? '選填' : undefined"
                      class="w-full min-w-0 rounded-md border border-slate-400 bg-white px-2 py-2 text-slate-900 placeholder:text-slate-500 hover:border-slate-500 focus:border-slate-600 focus:outline-none focus:ring-2 focus:ring-slate-200"
                      :class="{ 'text-right tabular-nums': priceFields.has(key) }"
                      @change="changeCell(row, key, $event)" @keydown.enter="$event.target.blur()" @keydown.esc="$event.target.value = (key === 'brand' ? brandLabel(row) : row[key]) ?? ''; $event.target.blur()">
                    <span v-else :title="row[key] || undefined" :class="priceFields.has(key) ? 'whitespace-nowrap' : 'line-clamp-2 [overflow-wrap:anywhere]'">{{ key === 'brand' ? brandLabel(row) : priceFields.has(key) ? number(row[key]) : (row[key] ?? '—') }}</span>
                  </td>
                  <td class="whitespace-nowrap border-t border-slate-100 px-4 py-1 text-right font-semibold tabular-nums">{{ number(effectiveRetail(row)) }}</td>
                  <td v-if="editing" class="whitespace-nowrap border-t border-slate-100 px-4 py-1">
                    <select :value="row.status" class="rrp-control" aria-label="商品狀態"
                      :title="isPendingRrpProduct(row) ? '填妥商品描述和原始零售價後，即可改為顯示' : undefined" @change="edit(row, 'status', $event.target.value)">
                      <option v-for="(label, key) in statusLabels" :key="key" :value="key"
                        :disabled="key === 'active' && row.status !== 'active' && isPendingRrpProduct(row)">{{ key === 'hidden' && isPendingRrpProduct(row) ? '待建檔' : label }}</option>
                    </select>
                    <button v-if="drafts[row.id]" class="ml-2 underline" @click="removeDraft(row)">{{ original.has(row.id) ? '還原草稿' : '刪除草稿' }}</button>
                    <button v-if="duplicateMatch.has(row.id)" type="button" class="block text-amber-800 underline"
                      @click="findDuplicate(duplicateMatch.get(row.id))">
                      {{ duplicateMatch.get(row.id).exact ? '查看重複 Item' : '查看疑似重複 SKU' }}
                    </button>
                  </td>
                </tr>
                <tr v-if="windowEnd < visible.length" aria-hidden="true">
                  <td :colspan="fields.length + (editing ? 2 : 1)" class="p-0" :style="{ height: (visible.length - windowEnd) * ROW_HEIGHT + 'px' }"></td>
                </tr>
                <tr v-if="!visible.length"><td :colspan="fields.length + (editing ? 2 : 1)" class="p-6 text-center text-slate-500">沒有符合的商品</td></tr>
              </tbody>
            </table>
          </div>
          <footer class="flex flex-wrap items-center justify-between gap-3 text-sm text-slate-600">
            <span>{{ visible.length }} 筆商品<span v-if="staged.length"> · {{ staged.length }} 筆待發佈</span></span>
          </footer>
        </div>
      </div>
    </fieldset>
  </section>
</template>

<style scoped>
.rrp-card { @apply rounded-2xl border border-slate-200 bg-white shadow-sm; }
.rrp-button { @apply rounded-xl border border-slate-300 bg-white px-4 py-2.5 text-sm font-semibold text-slate-700 shadow-sm transition enabled:hover:bg-slate-50 disabled:cursor-not-allowed disabled:text-slate-300; }
.rrp-primary { @apply rounded-xl bg-slate-950 px-4 py-2.5 text-sm font-semibold text-white shadow-sm transition enabled:hover:bg-slate-800 disabled:cursor-not-allowed disabled:bg-slate-300; }
.rrp-control { @apply rounded-xl border border-slate-300 bg-white px-3 py-2.5 text-sm text-slate-700 outline-none focus:border-slate-700 focus:ring-2 focus:ring-slate-200; }
</style>

