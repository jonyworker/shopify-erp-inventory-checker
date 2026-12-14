import { describe, expect, it } from 'vitest'
import * as XLSX from 'xlsx'
import { calculatedWholesale, checkRrpRows, readRrpWorkbook, rrpWorkbookFile, wholesaleRatesFor } from './rrpMaintenance'

const product = {
  brand: 'Magpul', category: 'ACC', item: '0001', sku: 'SKU-01',
  description: 'Sample product', retail: 3000, clearance: null, status: 'active'
}

describe('RRP 價格維護', () => {
  it('找出封存品項重複與同品牌 SKU 疑義，同時保留前導零', () => {
    const collisions = checkRrpRows([
      { ...product, status: 'archived' },
      { ...product, item: ' 0001 ' },
      { ...product, item: '1' }
    ])
    expect(collisions.errors).toHaveLength(1)
    expect(collisions.warnings).toHaveLength(2)
  })

  it('讀取可辨識的品牌工作表，保留格式化品號和來源', () => {
    const book = XLSX.utils.book_new()
    const sheet = XLSX.utils.aoa_to_sheet([
      ['Magpul'], ['Item', 'SKU', 'Description', 'Retail Price (TWD)'],
      [1, 'sku-01', 'Sample', 3000]
    ])
    sheet.A3.z = '0000'
    XLSX.utils.book_append_sheet(book, sheet, 'Magpul (ACC)')
    XLSX.utils.book_append_sheet(book, XLSX.utils.aoa_to_sheet([['Gentex']]), 'Gentex')
    const result = readRrpWorkbook(XLSX.write(book, { type: 'buffer' }), () => 'sample')
    expect(result.rows).toMatchObject([{ brand: 'Magpul', category: 'ACC', item: '0001', retail: 3000 }])
    expect(result.sources.sample).toBe('Magpul (ACC)')
    expect(result.issues[0]).toContain('Gentex')
  })

  it('依已發佈出清價產生現行價格表', async () => {
    const file = rrpWorkbookFile({ rows: [{ ...product, clearance: 2400 }, { ...product, item: '0002' }], version: 7 })
    expect(file.name).toBe('PTS-RRP-v7.xlsx')
    const book = XLSX.read(await file.arrayBuffer())
    const prices = XLSX.utils.sheet_to_json(book.Sheets.RRP)
    expect(prices.map(row => [row.Item, row['Retail Price (TWD)']])).toEqual([['0001', 2400], ['0002', 3000]])
  })
})

describe('批發價計算', () => {
  it('使用出清後的最終零售價，並四捨五入至元', () => {
    expect(calculatedWholesale({ retail: 3500, clearance: 2700, wholesale: 2030 }, 75)).toBe(2025)
    expect(calculatedWholesale({ retail: 2702, clearance: null }, 75)).toBe(2027)
  })
})

it('所有品牌預設顯示三個折數，並尊重明確儲存的顯示設定', () => {
  expect(wholesaleRatesFor({}, 'ASP')).toEqual([70, 75, 80])
  expect(wholesaleRatesFor({ asp: [75] }, ' ASP ')).toEqual([75])
  expect(wholesaleRatesFor({ asp: [] }, 'ASP')).toEqual([])
})

it('將只有 Item 的 Excel 列匯入為隱藏品號，資料完整前禁止顯示', () => {
  const book = XLSX.utils.book_new()
  XLSX.utils.book_append_sheet(book, XLSX.utils.aoa_to_sheet([
    ['Item', 'SKU', 'Description', 'Retail Price'],
    ['00123', '', '', '']
  ]), 'Example')
  const { rows, issues } = readRrpWorkbook(XLSX.write(book, { type: 'buffer' }), () => 'reserved')
  expect(issues).toEqual([])
  expect(rows).toMatchObject([{ item: '00123', retail: null, description: '', status: 'hidden' }])
  expect(checkRrpRows(rows).errors).toEqual([])
  expect(checkRrpRows([{ ...rows[0], status: 'active' }]).errors).toHaveLength(1)
  expect(checkRrpRows([{ ...rows[0], status: 'active', description: 'Example', retail: 100 }]).errors).toEqual([])
})
