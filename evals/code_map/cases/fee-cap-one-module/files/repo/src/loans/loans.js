const { lateFee } = require("./fees");
const { dueDate } = require("./due");

function checkout(book, member, today) {
  return { book, member, out: today, due: dueDate(today, 21), returned: null };
}

function giveBack(loan, today, ratePerDay) {
  const daysLate = Math.floor((today - loan.due) / 86400000);
  return { ...loan, returned: today, fee: lateFee(daysLate, ratePerDay) };
}

module.exports = { checkout, giveBack };
