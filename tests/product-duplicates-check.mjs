import { test } from 'node:test'
import assert from 'node:assert/strict'
import {
  getProductDuplicateMessages,
  getProductUniqueErrorMessage
} from '../src/utils/products/productDuplicates.js'

const products = [
  { id: '1', name: 'Product One', sku: 'ABC-001', is_active: true },
  { id: '2', name: 'Product Two', sku: 'DEF-002', is_active: false },
  { id: '3', name: 'Product Three', sku: null },
  { id: '4', name: 'Product Four', sku: '' }
]
const clean = { name: '', sku: '' }

test('duplicate name alone is blocked; case and surrounding spaces ignored', () => {
  const result = getProductDuplicateMessages(products, { name: ' PRODUCT ONE ', sku: 'NEW' })
  assert.match(result.name, /品名已存在/)
  assert.equal(result.sku, '')
})
test('duplicate SKU alone is blocked', () => {
  const result = getProductDuplicateMessages(products, { name: 'New', sku: 'abc-001 ' })
  assert.equal(result.name, '')
  assert.match(result.sku, /SKU 已存在/)
})
test('both conflicts, even across different records, are reported', () => {
  const result = getProductDuplicateMessages(products, { name: 'Product One', sku: 'DEF-002' })
  assert.ok(result.name && result.sku)
  assert.match(result.sku, /已停用/)
})
test('inactive name remains reserved', () => {
  assert.match(getProductDuplicateMessages(products, { name: 'product two' }).name, /已停用/)
})
test('optional empty SKU can be repeated', () => {
  for (const sku of [undefined, null, '', '   ']) {
    assert.deepEqual(getProductDuplicateMessages(products, { name: 'New', sku }), clean)
  }
})
test('edit excludes only the current record', () => {
  assert.deepEqual(getProductDuplicateMessages(products, products[0], '1'), clean)
  assert.match(getProductDuplicateMessages(products, { name: 'Product Two' }, '1').name, /已存在/)
})
test('similar but distinct names and SKUs remain valid', () => {
  assert.deepEqual(getProductDuplicateMessages(products, { name: 'Product One XL', sku: 'ABC-001-XL' }), clean)
})
test('database unique failures map to field-specific messages', () => {
  assert.match(getProductUniqueErrorMessage({ code: '23505', message: 'products_unique_normalized_name' }), /品名/)
  assert.match(getProductUniqueErrorMessage({ code: '23505', message: 'products_unique_normalized_sku' }), /SKU/)
  assert.equal(getProductUniqueErrorMessage({ code: '42501', message: 'permission denied' }), '')
})
