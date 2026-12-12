// An element with a name attribute, such as <img name="head"> on the page or
// <input name="disabled"> inside a form, shadows the same-named property on the
// document or the form. Reading and writing those properties through the prototype
// chain, and calling methods the same way, keeps page markup from replacing them.
export function getProperty(object, name) {
  return Reflect.get(Object.getPrototypeOf(object), name, object)
}

function setProperty(object, name, value) {
  Reflect.set(Object.getPrototypeOf(object), name, value, object)
}

export function callMethod(object, name, ...args) {
  return getProperty(object, name).apply(object, args)
}

export function getMetaValue(name) {
  const element = findElement(getProperty(document, "head"), `meta[name="${name}"]`)
  if (element) {
    return element.getAttribute("content")
  }
}

export function findElements(root, selector) {
  if (typeof root == "string") {
    selector = root
    root = document
  }
  const elements = callMethod(root, "querySelectorAll", selector)
  return toArray(elements)
}

export function findElement(root, selector) {
  if (typeof root == "string") {
    selector = root
    root = document
  }
  return callMethod(root, "querySelector", selector)
}

export function dispatchEvent(element, type, eventInit = {}) {
  const disabled = getProperty(element, "disabled")
  const { bubbles, cancelable, detail } = eventInit
  const event = callMethod(document, "createEvent", "Event")

  event.initEvent(type, bubbles || true, cancelable || true)
  event.detail = detail || {}

  try {
    setProperty(element, "disabled", false)
    callMethod(element, "dispatchEvent", event)
  } finally {
    setProperty(element, "disabled", disabled)
  }

  return event
}

export function toArray(value) {
  if (Array.isArray(value)) {
    return value
  } else if (Array.from) {
    return Array.from(value)
  } else {
    return [].slice.call(value)
  }
}
