<script setup>
import { computed, inject, onBeforeUnmount, ref } from 'vue'
import { supabase } from '@/lib/supabaseClient'
import { getProducts } from '@/utils/products/productRepository'

const props = defineProps({ permit: { type: Object, required: true } })
const start = inject('startPermitRenewal')
const dialog = ref(null)
const busy = ref(false)
const error = ref('')
const catalog = ref([])
const items = ref([])
const selected = ref([])
const editing = ref(null)
const query = ref('')
const target = ref('')
const key = value => String(value ?? '').trim().toLowerCase()
const byId = computed(() => new Map(catalog.value.map(p => [p.id, p])))
const counts = computed(() => {
  const names = new Map()
  for (const p of catalog.value) names.set(key(p.name), (names.get(key(p.name)) || 0) + 1)
  return names
})
const rows = computed(() => items.value.map(item => {
  const product = byId.value.get(item.product_id)
  const count = counts.value.get(key(item.goods_name)) || 0
  let status = '尚未對應'
  if (product && !product.is_active) status = '產品已停用'
  else if (product && key(product.name) !== key(item.goods_name)) status = '品名不同'
  else if (product && count > 1) status = '同名多筆，請確認'
  else if (product) status = '已對應'
  else if (item.product_id) status = '無法讀取產品'
  else if (item.product_link_manual) status = '已解除'
  else if (count > 1) status = '同名多筆'
  else if (!count) status = '找不到同名產品'
  return { ...item, product, status, enabled: !!product?.is_active }
}))
const available = computed(() => rows.value.filter(r => r.enabled))
const chosen = computed(() => rows.value.filter(r => r.enabled && selected.value.includes(r.id)))
const all = computed(() => available.value.length > 0 && chosen.value.length === available.value.length)
const duplicates = computed(() => new Set(chosen.value.map(r => r.product_id)).size !== chosen.value.length)
const options = computed(() => catalog.value.filter(p => p.is_active &&
  key([p.name, p.sku, p.id].join(' ')).includes(key(query.value))))

async function readItems() {
  const { data, error } = await supabase.from('permit_items')
    .select('id,item_no,goods_name,product_id,product_link_manual')
    .eq('permit_id', props.permit.id)
  if (error) throw error
  if (!data.length || data.length !== props.permit.permit_items.length)
    throw new Error('貨品明細已變更或未完整載入，請重新開啟公文')
  return data.sort((a,b) => Number(a.item_no) - Number(b.item_no))
}

async function run(action) {
  if (busy.value) return
  busy.value = true
  error.value = ''
  try { await action() }
  catch (e) { error.value = e.message || '操作失敗，請稍後再試' }
  finally { busy.value = false }
}

function open() {
  items.value = []
  selected.value = []
  editing.value = null
  dialog.value.showModal()
  run(async () => {
    const [list, products] = await Promise.all([readItems(), getProducts()])
    items.value = list
    catalog.value = products
    selected.value = available.value.filter(r => r.status === '已對應').map(r => r.id)
  })
}

function edit(row) {
  editing.value = row.id
  query.value = ''
  target.value = ''
  error.value = ''
}

function save(row, id) {
  if (!id && !window.confirm('解除這筆關聯後，系統會保留未關聯狀態，直到手動指定。確定解除？')) return
  run(async () => {
    const { error } = await supabase.rpc('pts_set_permit_product', {
      p_item: row.id, p_expected: row.product_id, p_product: id
    })
    if (error) throw error
    const item = items.value.find(i => i.id === row.id)
    item.product_id = id
    item.product_link_manual = true
    selected.value = selected.value.filter(v => v !== row.id)
    if (id) selected.value.push(row.id)
    editing.value = null
  })
}

function transfer() {
  if (!chosen.value.length || duplicates.value || editing.value) return
  run(async () => {
    const latest = new Map((await readItems()).map(i => [i.id, i]))
    if (chosen.value.some(r => latest.get(r.id)?.product_id !== r.product_id))
      throw new Error('產品關聯已變更，請關閉視窗後重新確認')
    start(chosen.value.map(({ product: p }) => ({ id: p.id, name: p.name, type: p.product_type })))
    dialog.value?.close()
  })
}
onBeforeUnmount(() => dialog.value?.close())
</script>

<template>
  <button type="button" class="ml-auto mr-3 rounded-lg bg-slate-900 px-4 py-2 text-sm font-semibold text-white"
    :disabled="busy" @click="open">重新申請</button>
  <dialog ref="dialog" aria-labelledby="renew-title" @cancel="busy && $event.preventDefault()"
    class="fixed inset-0 m-auto max-h-[90vh] w-[94vw] max-w-3xl rounded-2xl bg-white p-0 text-slate-900 shadow-xl backdrop:bg-slate-950/40">
    <div class="flex max-h-[88vh] flex-col text-sm">
      <header class="border-b p-5">
        <h2 id="renew-title" class="text-lg font-bold">重新申請</h2>
        <p class="my-2 text-slate-600">原申辦案號 {{ permit.application_no || '未填' }} · 新案號將留空</p>
        <p class="mb-4 text-slate-500">請核對公文原名與目前產品。指定或解除關聯會立即儲存，關閉視窗仍會保留。</p>
        <label><input type="checkbox" :checked="all" :indeterminate="!!chosen.length && !all"
          :disabled="busy || !available.length || !!editing"
          @change="selected = $event.target.checked ? available.map(r => r.id) : []">
          全選可帶入項目（{{ available.length }} / {{ rows.length }}）</label>
      </header>
      <div class="min-h-0 flex-1 divide-y overflow-y-auto px-5">
        <section v-for="r in rows" :key="r.id" class="py-4">
          <div class="flex items-start gap-3">
            <input v-model="selected" type="checkbox" :value="r.id" :aria-label="r.goods_name"
              class="mt-1 h-4 w-4 shrink-0" :disabled="busy || !r.enabled || !!editing">
            <div class="min-w-0 flex-1 break-words">
              <p class="font-semibold">{{ r.item_no }} · {{ r.goods_name }}</p>
              <p v-if="r.product" class="my-1 text-slate-600">目前產品　{{ r.product.name }}</p>
              <p v-if="r.product?.sku" class="break-all font-mono text-xs text-slate-600">SKU　{{ r.product.sku }}</p>
              <p v-if="r.product" class="break-all text-xs text-slate-500">{{ r.product.id }}</p>
              <span :class="r.status === '已對應' ? 'text-emerald-700' : 'text-amber-700'">{{ r.status }}</span>
            </div>
            <button type="button" class="text-blue-700" :disabled="busy || !!editing" @click="edit(r)">
              {{ r.product_id ? '管理關聯' : '指定產品' }}
            </button>
          </div>
          <div v-if="editing === r.id" class="mt-3 space-y-3 rounded-xl bg-slate-50 p-3">
            <input v-model="query" type="search" placeholder="搜尋品名、SKU 或 UUID" aria-label="搜尋產品"
              class="w-full rounded-lg border p-2" :disabled="busy" @input="target = ''">
            <select v-model="target" aria-label="選擇產品" class="w-full rounded-lg border p-2" :disabled="busy">
              <option value="">請選擇產品（{{ options.length }}）</option>
              <option v-for="p in options" :key="p.id" :value="p.id">
                {{ p.name }} · {{ p.product_type === 'gun' ? '全槍' : '零件' }} · {{ p.sku || '' }} {{ p.id }}
              </option>
            </select>
            <div class="flex flex-wrap justify-end gap-4">
              <button v-if="r.product_id" type="button" class="mr-auto text-red-700" :disabled="busy" @click="save(r, null)">解除關聯</button>
              <button type="button" :disabled="busy" @click="editing = null">取消</button>
              <button type="button" class="text-blue-700 disabled:opacity-40" :disabled="busy || !target || target === r.product_id"
                @click="save(r, target)">儲存關聯</button>
            </div>
          </div>
        </section>
      </div>
      <footer class="border-t p-5">
        <p v-if="busy" role="status">處理中…</p>
        <p v-if="error || duplicates" role="alert" class="mb-2 text-red-700">{{ error || '多筆明細指向同一產品，請只勾選其中一筆。' }}</p>
        <div class="flex items-center justify-end gap-4">
          <button type="button" :disabled="busy" @click="dialog.close()">關閉</button>
          <button type="button" class="rounded-lg bg-slate-900 px-4 py-2 text-white disabled:opacity-40"
            :disabled="busy || !chosen.length || duplicates || !!editing" @click="transfer">
            帶入申請書建立器（{{ chosen.length }}）
          </button>
        </div>
      </footer>
    </div>
  </dialog>
</template>
