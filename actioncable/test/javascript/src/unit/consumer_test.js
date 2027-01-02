import consumerTest from "../test_helpers/consumer_test_helper"

const {module} = QUnit

module("ActionCable.Consumer", () => {
  consumerTest("#connect", {connect: false}, ({consumer, server, assert, done}) => {
    server.on("connection", () => {
      assert.equal(consumer.connect(), false)
      done()
    })

    consumer.connect()
  })

  consumerTest("#disconnect", ({consumer, client, done}) => {
    client.addEventListener("close", done)
    consumer.disconnect()
  })

  consumerTest("#disconnect cancels a scheduled reopen", ({consumer, connection, assert, done}) => {
    let attempts = 0
    connection.open = () => attempts++
    connection.reopen()
    consumer.disconnect()

    setTimeout(() => {
      assert.equal(attempts, 0)
      done()
    }, connection.constructor.reopenDelay)
  })

  consumerTest("#disconnect cancels a pending visibility check", ({consumer, connection, monitor, assert, done}) => {
    let attempts = 0
    connection.reopen = () => attempts++
    Object.defineProperty(document, "visibilityState", { configurable: true, value: "visible" })
    try {
      monitor.visibilityDidChange()
    } finally {
      delete document.visibilityState
    }
    consumer.disconnect()

    setTimeout(() => {
      assert.equal(attempts, 0)
      done()
    }, 250)
  })

  consumerTest("#addSubProtocol", {subprotocols: "some subprotocol"}, ({consumer, server, assert, done}) => {
    server.on("connection", () => {
      assert.equal(consumer.subprotocols.length, 1)
      assert.equal(consumer.subprotocols[0], "some subprotocol")
      done()
    })
  })
})
