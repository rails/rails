import { DirectUpload, dispatchEvent } from "@rails/activestorage"

export class AttachmentUpload {
  constructor(attachment, element, file = attachment.file) {
    this.attachment = attachment
    this.element = element
    this.directUpload = new DirectUpload(file, this.directUploadUrl, this)
    this.file = file
    this.dispatch("initialize")
  }

  start() {
    return new Promise((resolve, reject) => {
      this.directUpload.create((error, blob) => this.directUploadDidComplete(error, blob, resolve, reject))
      this.dispatch("start")
    })
  }

  directUploadWillCreateBlobWithXHR(xhr) {
    this.dispatch("before-blob-request", { xhr })
  }

  directUploadWillStoreFileWithXHR(xhr) {
    this.dispatch("before-storage-request", { xhr })
    xhr.upload.addEventListener("progress", event => {
      // Scale upload progress to 0-90% range
      const progress = (event.loaded / event.total) * 90
      if (progress) {
        this.dispatch("progress", { progress: progress })
      }
    })

    // Start simulating progress after upload completes. "load" fires only
    // when the upload itself succeeded; "loadend" also fires on error/abort.
    xhr.upload.addEventListener("load", () => {
      this.simulateResponseProgress(xhr)
    })
  }

  simulateResponseProgress(xhr) {
    let progress = 90
    const startTime = Date.now()

    const updateProgress = () => {
      // Simulate progress from 90% to 99% over estimated time
      const elapsed = Date.now() - startTime
      const estimatedResponseTime = this.estimateResponseTime()
      const responseProgress = Math.min(elapsed / estimatedResponseTime, 1)
      progress = 90 + (responseProgress * 9) // 90% to 99%

      this.dispatch("progress", { progress })

      // Continue until response arrives or we hit 99%
      if (xhr.readyState !== XMLHttpRequest.DONE && progress < 99) {
        requestAnimationFrame(updateProgress)
      }
    }

    // Report completion only when the file was stored successfully;
    // "loadend" also fires for HTTP errors, network errors and aborts.
    xhr.addEventListener("loadend", () => {
      if (xhr.status >= 200 && xhr.status < 300) {
        this.dispatch("progress", { progress: 100 })
      }
    })

    requestAnimationFrame(updateProgress)
  }

  estimateResponseTime() {
    // Base estimate: 1 second for small files, scaling up for larger files
    const fileSize = this.file.size
    const MB = 1024 * 1024

    if (fileSize < MB) {
      return 1000 // 1 second for files under 1MB
    } else if (fileSize < 10 * MB) {
      return 2000 // 2 seconds for files 1-10MB
    } else {
      return 3000 + (fileSize / MB * 50) // 3+ seconds for larger files
    }
  }

  directUploadDidComplete(error, blob, resolve, reject) {
    if (error) {
      this.dispatchError(error, reject)
    } else {
      const attributes = {
        sgid: blob.attachable_sgid,
        url: this.createBlobUrl(blob.signed_id, blob.filename)
      }

      if (this.attachment && typeof this.attachment.setAttributes === "function") {
        this.attachment.setAttributes(attributes)
      }

      this.dispatch("success", { blob, hiddenInput: this.hiddenInput })
      this.dispatch("end")
      resolve(attributes)
    }
  }

  createBlobUrl(signedId, filename) {
    return this.blobUrlTemplate
      .replace(":signed_id", signedId)
      .replace(":filename", encodeURIComponent(filename))
  }

  dispatch(name, detail = {}) {
    detail.attachment = this.attachment
    detail.file = this.directUpload.file
    detail.id = this.directUpload.id
    return dispatchEvent(this.element, `direct-upload:${name}`, { detail })
  }

  dispatchError(error, reject) {
    const event = this.dispatch("error", { error })
    if (!event.defaultPrevented) {
      reject(error)
    }
  }

  get hiddenInput() {
    return this.element.inputElement
  }

  get directUploadUrl() {
    return this.element.dataset.directUploadUrl
  }

  get blobUrlTemplate() {
    return this.element.dataset.blobUrlTemplate
  }
}
