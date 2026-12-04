export function formatPrice(cents) {
  return `$${(cents / 100).toFixed(2)}`;
}

export function cartTotal(items) {
  return items.reduce((sum, item) => sum + item.priceCents * item.qty, 0);
}

export function describeCart(items) {
  const units = items.reduce((sum, item) => sum + item.qty, 0);
  if (units === 0) return "Cart is empty";
  return units === 1 ? "1 item" : `${units} items`;
}
