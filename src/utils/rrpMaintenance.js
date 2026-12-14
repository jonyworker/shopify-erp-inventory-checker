import * as XLSX from 'xlsx'

export const normalizeCode = value => String(value ?? '').trim().toLowerCase()
export const effectiveRetail = row => row.clearance ?? row.retail

export const WHOLESALE_RATES = Object.freeze([70, 75, 80])

export function wholesaleRatesFor(rules, brand) {
  const rates = rules[normalizeCode(brand)]
  return Array.isArray(rates) ? rates : WHOLESALE_RATES
}

export function calculatedWholesale(row, rate) {
  const retail = effectiveRetail(row)
  return Number.isInteger(retail) && retail > 0 ? Math.round(retail * rate / 100) : null
}

const validRetail = value => Number.isInteger(value) && value > 0 && value <= 2147483647

export function isPendingRrpProduct(row) {
  return !row.description?.trim() || !validRetail(row.retail)
}

export function checkRrpRows(rows) {
  const items = new Map()
  const skus = new Map()
  const errors = []
  const warnings = []
  for (const row of rows) {
    const item = normalizeCode(row.item)
    const sku = normalizeCode(row.sku)
    const label = row.item || row.sku || '未填品號'
    if (!row.brand.trim() || (!item && !sku)) {
      errors.push(`${label} 缺少品牌或品號`)
    }
    if (isPendingRrpProduct(row) && (row.status === 'active' || !item)) {
      errors.push(`${label} 尚未建檔。請補齊商品描述與原始零售價，或保留 Item 並設為隱藏。`)
    }
    if ((row.retail != null && !validRetail(row.retail)) ||
      (row.clearance != null && !validRetail(row.clearance))) {
      errors.push(`${label} 的價格須為大於零且不超過 2,147,483,647 的整數`)
    }
    if ([row.wholesale, row.wholesale_70].some(price => price != null &&
      (!Number.isInteger(price) || price <= 0 || price > 2147483647))) {
      errors.push(`${label} 的批發價須為大於零且不超過 2,147,483,647 的整數`)
    }
    if (item && items.has(item)) errors.push(`Item ${row.item} 已存在（${items.get(item).brand}）`)
    if (item) items.set(item, row)
    const skuKey = JSON.stringify([normalizeCode(row.brand), sku])
    if (sku && skus.has(skuKey)) warnings.push(`${row.brand} 的 SKU ${row.sku} 疑似重複`)
    if (sku) skus.set(skuKey, row)
  }
  return { errors, warnings }
}

export function readRrpWorkbook(buffer, makeId = () => crypto.randomUUID()) {
  const book = XLSX.read(buffer)
  const rows = []
  const issues = []
  const sources = {}
  for (const name of book.SheetNames) {
    const sheet = book.Sheets[name]
    const formatted = XLSX.utils.sheet_to_json(sheet, { header: 1, raw: false, defval: '', blankrows: true })
    const headerIndex = formatted.findIndex(cols =>
      cols.some(cell => /^item$/i.test(cell.trim())) &&
      cols.some(cell => /^description$/i.test(cell.trim())) &&
      cols.some(cell => /^retail price/i.test(cell.trim())))
    if (headerIndex < 0 || name.trim() === 'Others') {
      issues.push(`${name}：需要人工確認表頭或所屬品牌，未匯入`)
      continue
    }
    const header = formatted[headerIndex]
    const itemCol = header.findIndex(cell => /^item$/i.test(cell.trim()))
    const skuCol = header.findIndex(cell => /^sku$/i.test(cell.trim()))
    const descCol = header.findIndex(cell => /^description$/i.test(cell.trim()))
    const priceCol = header.findIndex(cell => /^retail price/i.test(cell.trim()))
    const categoryMatch = /^Magpul \((ACC|EDC)\)$/i.exec(name.trim())
    const brand = categoryMatch ? 'Magpul' : name.trim().replace(/ \(dealer\)$/i, '')
    if (/\(dealer\)/i.test(name)) {
      issues.push(`${name}：經銷通路需獨立核對，未匯入`)
      continue
    }
    for (const [index, cells] of formatted.slice(headerIndex + 1).entries()) {
      const item = cells[itemCol]?.trim() ?? ''
      const sku = cells[skuCol]?.trim() ?? ''
      const description = cells[descCol]?.trim() ?? ''
      const price = cells[priceCol]?.trim() ?? ''
      if (![item, sku, description, price].some(Boolean)) continue
      const retail = price ? Number(price.replace(/,/g, '')) : null
      const pending = !description || retail == null
      if ((!item && !sku) || (pending && !item) || (price && !validRetail(retail))) {
        issues.push(`${name} 第 ${headerIndex + index + 2} 列：品號、描述或零售價需確認`)
        continue
      }
      const id = makeId()
      sources[id] = name
      rows.push({ id, brand, category: categoryMatch?.[1] ?? '', item, sku,
        description, retail, clearance: null, status: pending ? 'hidden' : 'active' })
    }
  }
  return { rows, issues, sources }
}

function makeRrpBook({ rows, version, wholesaleRules = {} }, changes, includeWholesale = false) {
  const book = XLSX.utils.book_new()
  const activeRates = includeWholesale ? WHOLESALE_RATES.filter(rate =>
    rows?.some(row => wholesaleRatesFor(wholesaleRules, row.brand).includes(rate))) : []
  const sheet = changes
    ? XLSX.utils.json_to_sheet(changes)
    : XLSX.utils.json_to_sheet(rows.map(row => ({
        Item: row.item,
        SKU: row.sku,
        Description: row.description,
        'Retail Price (TWD)': effectiveRetail(row),
        ...(includeWholesale ? {
          ...Object.fromEntries(activeRates.map(rate => [
            `WHS ${rate}% (TWD, 含稅)`,
            wholesaleRatesFor(wholesaleRules, row.brand).includes(rate) ? calculatedWholesale(row, rate) : null
          ]))
        } : {}),
        Brand: row.brand,
        Category: row.category
      })))
  XLSX.utils.book_append_sheet(book, sheet, changes ? '調價明細' : 'RRP')
  XLSX.utils.book_append_sheet(book, XLSX.utils.aoa_to_sheet([
    ['發佈版本', version], ['匯出時間', new Date().toISOString()]
  ]), '版本')
  return book
}

export function rrpWorkbookFile(data) {
  const bytes = XLSX.write(makeRrpBook(data), { bookType: 'xlsx', type: 'array' })
  return new File([bytes], `PTS-RRP-v${data.version}.xlsx`)
}

export function exportRrpWorkbook(data, changes, includeWholesale = false) {
  const { version } = data
  XLSX.writeFile(makeRrpBook(data, changes, includeWholesale), `PTS-RRP-v${version}${changes ? '-changes' : ''}.xlsx`)
}
