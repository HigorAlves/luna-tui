function normaliseName(name) {
  return String(name);
}

function addMember(list, name) {
  return [...list, { name: normaliseName(name), joined: null }];
}

module.exports = { normaliseName, addMember };
