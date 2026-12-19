import {
  for_each = var.adopt_existing ? local.foundation : {}
  to       = helm_release.foundation[each.key]
  id       = "${each.value.namespace}/${each.key}"
}

import {
  for_each = var.adopt_existing ? local.apps : {}
  to       = helm_release.apps[each.key]
  id       = "${each.value.namespace}/${each.key}"
}

import {
  for_each = var.adopt_existing ? toset(["kargo"]) : toset([])
  to       = helm_release.kargo
  id       = "kargo/kargo"
}
