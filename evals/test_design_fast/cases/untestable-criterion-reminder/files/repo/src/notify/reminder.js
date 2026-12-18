// Text of a reminder for a loan.
function formatReminder(loan) {
  return "Please return " + loan.title + ".";
}

module.exports = { formatReminder };
