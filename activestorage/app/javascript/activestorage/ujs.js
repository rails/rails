import { DirectUploadsController } from "./direct_uploads_controller"
import { findElement, callMethod, getProperty } from "./helpers"

const processingAttribute = "data-direct-uploads-processing"
const submitButtonsByForm = new WeakMap
let started = false

export function start() {
  if (!started) {
    started = true
    callMethod(document, "addEventListener", "click", didClick, true)
    callMethod(document, "addEventListener", "submit", didSubmitForm, true)
    callMethod(document, "addEventListener", "ajax:before", didSubmitRemoteElement)
  }
}

function didClick(event) {
  const button = callMethod(event.target, "closest", "button, input")
  if (button && button.type === "submit" && button.form) {
    submitButtonsByForm.set(button.form, button)
  }
}

function didSubmitForm(event) {
  handleFormSubmissionEvent(event)
}

function didSubmitRemoteElement(event) {
  if (getProperty(event.target, "tagName") == "FORM") {
    handleFormSubmissionEvent(event)
  }
}

function handleFormSubmissionEvent(event) {
  const form = event.target

  if (callMethod(form, "hasAttribute", processingAttribute)) {
    event.preventDefault()
    return
  }

  const controller = new DirectUploadsController(form)
  const { inputs } = controller

  if (inputs.length) {
    event.preventDefault()
    callMethod(form, "setAttribute", processingAttribute, "")
    inputs.forEach(disable)
    controller.start(error => {
      callMethod(form, "removeAttribute", processingAttribute)
      if (error) {
        inputs.forEach(enable)
      } else {
        submitForm(form)
      }
    })
  }
}

function submitForm(form) {
  let button = submitButtonsByForm.get(form) || findElement(form, "input[type=submit], button[type=submit]")

  if (button) {
    const { disabled } = button
    button.disabled = false
    button.focus()
    button.click()
    button.disabled = disabled
  } else {
    button = callMethod(document, "createElement", "input")
    button.type = "submit"
    button.style.display = "none"
    callMethod(form, "appendChild", button)
    button.click()
    callMethod(form, "removeChild", button)
  }
  submitButtonsByForm.delete(form)
}

function disable(input) {
  input.disabled = true
}

function enable(input) {
  input.disabled = false
}
