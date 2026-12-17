function normaliseName(name) {
  return name.trim().replace(/\s+/g, " ");
}

function addMember(list, name) {
  return [...list, { name: normaliseName(name), joined: null }];
}

module.exports = { normaliseName, addMember };
