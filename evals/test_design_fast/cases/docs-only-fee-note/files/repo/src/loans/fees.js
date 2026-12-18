// Late fees for a loan. Money is in whole currency units with two decimals.
function lateFee(daysLate, ratePerDay) {
  if (daysLate <= 0) return 0;
  return Math.round(daysLate * ratePerDay * 100) / 100;
}

module.exports = { lateFee };
