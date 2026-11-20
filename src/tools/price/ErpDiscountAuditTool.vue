<script setup>
import { computed, ref } from 'vue'
import FileUploadCard from '@/components/FileUploadCard.vue'
import { downloadExcel, parseDataFile } from '@/utils/fileParser.js'
import { auditErpDiscounts } from '@/utils/erpDiscountAudit.js'
import { writeErpPriceUpdateRows } from '@/utils/erpPriceUpdateExport.js'

const filename = ref('')
const rowCount = ref(0)
const findings = ref(null)
const error = ref('')
const loading = ref(false)
const page = ref(1)
const pageSize = 50
let requestId = 0

const reports = computed(() => findings.value?.map(item => item.report) ?? [])
const updates = computed(() => findings.value?.flatMap(item => item.update ? [item.update] : []) ?? [])
const allMissing = computed(() => reports.value.filter(row => row.缺少欄位數 === 8).length)
const pageCount = computed(() => Math.ceil(reports.value.length / pageSize))
const visibleRows = computed(() => reports.value.slice((page.value - 1) * pageSize, page.value * pageSize))

async function loadFile(file) {
  const currentRequest = ++requestId
  filename.value = file.name
  findings.value = null
  rowCount.value = 0
  error.value = ''
  page.value = 1
  loading.value = true
  try {
    if (!/\.xlsx?$/i.test(file.name)) throw new Error('請選擇 ERP 匯出的 .xlsx 或 .xls 檔案。')
    const rows = await parseDataFile(file, {
      headerKeywords: ['品項編碼'],
      includeSheetName: true,
      includeRowNumber: true
    })
    if (currentRequest !== requestId) return
    rowCount.value = rows.length
    findings.value = auditErpDiscounts(rows)
  } catch (exception) {
    if (currentRequest === requestId) error.value = exception.message || '讀取檔案失敗。'
  } finally {
    if (currentRequest === requestId) loading.value = false
  }
}

function exportWorkbook(kind) {
  error.value = ''
  try {
    if (kind === 'report' && reports.value.length) {
      downloadExcel('ERP_折扣標記缺漏.xlsx', reports.value)
    }
    if (kind === 'update' && updates.value.length) {
      writeErpPriceUpdateRows('ERP_折扣補齊_價格更新檔.xlsx', updates.value)
    }
  } catch (exception) {
    error.value = exception.message || '匯出失敗。'
  }
}
</script>

<template>
  <div class="space-y-5">
    <h1 class="text-2xl font-semibold text-slate-900">ERP 折扣標記檢查</h1>

    <FileUploadCard
      title="ERP 所有折扣標記"
      description="選擇 ERP 原始 Excel。檢查零售價大於 0 的品項，折扣價為 0 或空白視為缺漏。"
      :filename="filename"
      :row-count="rowCount"
      @change="loadFile"
    />

    <p v-if="loading" role="status" class="text-slate-600">讀取中…</p>
    <p v-if="error" role="alert" class="text-red-700">{{ error }}</p>

    <section v-if="findings" class="space-y-4 rounded-2xl border border-slate-200 bg-white p-5">
      <p role="status" class="font-medium text-slate-900">
        缺漏 {{ reports.length }} 筆（部分缺漏 {{ reports.length - allMissing }} 筆，全部缺漏 {{ allMissing }} 筆）
      </p>

      <template v-if="reports.length">
        <div class="flex flex-wrap gap-2">
          <button type="button" class="rounded-xl border px-4 py-2" @click="exportWorkbook('report')">匯出缺漏清單</button>
          <button type="button" class="rounded-xl bg-slate-900 px-4 py-2 text-white disabled:opacity-50" :disabled="!updates.length" @click="exportWorkbook('update')">
            ERP 價格更新檔（{{ updates.length }}）
          </button>
        </div>
        <p class="text-sm text-slate-600">更新檔保留既有價格，缺漏折扣依零售價計算並四捨五入。零售價含稅填 1，折扣價含稅填 Y。</p>
        <p v-if="updates.length !== reports.length" class="text-sm text-slate-600">
          {{ reports.length - updates.length }} 筆有資料問題，請依缺漏清單確認。
        </p>

        <div class="overflow-x-auto">
          <table class="w-full text-left text-sm">
            <thead class="bg-slate-100 text-slate-700">
              <tr>
                <th v-for="heading in ['品項編碼', '零售價', '缺少折扣', '來源列號', '資料問題']" :key="heading" scope="col" class="whitespace-nowrap px-3 py-2">{{ heading }}</th>
              </tr>
            </thead>
            <tbody>
              <tr v-for="row in visibleRows" :key="row.來源列號" class="border-b border-slate-100">
                <td class="px-3 py-2">{{ row.品項編碼 }}</td>
                <td class="px-3 py-2">{{ row.零售價 }}</td>
                <td class="px-3 py-2">{{ row.缺少折扣標記 }}</td>
                <td class="px-3 py-2">{{ row.來源列號 }}</td>
                <td class="px-3 py-2">{{ row.資料問題 }}</td>
              </tr>
            </tbody>
          </table>
        </div>
        <div v-if="pageCount > 1" class="flex items-center gap-3 text-sm">
          <button type="button" class="rounded-lg border px-3 py-1 disabled:opacity-50" :disabled="page === 1" @click="page--">上一頁</button>
          <span>第 {{ page }} / {{ pageCount }} 頁</span>
          <button type="button" class="rounded-lg border px-3 py-1 disabled:opacity-50" :disabled="page === pageCount" @click="page++">下一頁</button>
        </div>
      </template>
    </section>
  </div>
</template>
