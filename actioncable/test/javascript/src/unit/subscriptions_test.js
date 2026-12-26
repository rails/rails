import consumerTest from "../test_helpers/consumer_test_helper"
import * as ActionCable from "../../../../app/javascript/action_cable/index"

const {module} = QUnit

module("ActionCable.Subscriptions", () => {
  consumerTest("create subscription with channel string", ({consumer, server, assert, done}) => {
    const channel = "chat"

    server.on("message", (message) => {
      const data = JSON.parse(message)
      assert.equal(data.command, "subscribe")
      assert.equal(data.identifier, JSON.stringify({channel}))
      done()
    })

    consumer.subscriptions.create(channel)
  })

  consumerTest("create subscription with channel object", ({consumer, server, assert, done}) => {
    const channel = {channel: "chat", room: "action"}

    server.on("message", (message) => {
      const data = JSON.parse(message)
      assert.equal(data.command, "subscribe")
      assert.equal(data.identifier, JSON.stringify(channel))
      done()
    })

    consumer.subscriptions.create(channel)
  })

  consumerTest("unsubscribing in initialized sends no commands and leaves nothing to retry", ({consumer, server, assert, done}) => {
    const commands = []
    server.on("message", (message) => commands.push(JSON.parse(message).command))

    const subscription = consumer.subscriptions.create("chat", {
      initialized() { this.unsubscribe() }
    })

    assert.deepEqual(commands, [])
    assert.notOk(consumer.subscriptions.guarantor.pendingIdentifiers.has(subscription.identifier))
    done()
  })

  consumerTest("a replacement can unsubscribe the previous subscription in initialized", ({consumer, server, assert, done}) => {
    const commands = []
    server.on("message", (message) => commands.push(JSON.parse(message).command))

    const first = consumer.subscriptions.create("chat")
    server.broadcastTo(first, {message_type: "confirmation"}, () => {
      consumer.subscriptions.create("chat", {
        initialized() { first.unsubscribe() }
      })

      assert.deepEqual(commands, ["subscribe", "unsubscribe", "subscribe"])
      done()
    })
  })

  consumerTest("a subscription unsubscribed by a sibling's connected callback is not connected", ({consumer, server, assert, done}) => {
    server.on("message", (message) => {
      const {command, identifier} = JSON.parse(message)
      if (command === "subscribe") {
        setTimeout(() => server.send(JSON.stringify({identifier, type: ActionCable.INTERNAL.message_types.confirmation})), 5)
      }
    })

    const calls = []
    consumer.subscriptions.create("chat", {
      connected() { calls.push("first"); second.unsubscribe() }
    })
    const second = consumer.subscriptions.create("chat", {
      connected() { calls.push("second") }
    })
    consumer.subscriptions.create("chat", {
      connected() {
        calls.push("third")
        assert.deepEqual(calls, ["first", "third"])
        done()
      }
    })
  })

  consumerTest("a subscription reset by a sibling's connected callback is not connected", ({consumer, server, assert, done}) => {
    server.on("message", (message) => {
      const {command, identifier} = JSON.parse(message)
      if (command === "subscribe") {
        setTimeout(() => server.send(JSON.stringify({identifier, type: ActionCable.INTERNAL.message_types.confirmation})), 5)
      }
    })

    const calls = []
    consumer.subscriptions.create("chat", {
      connected() {
        calls.push("first")
        // Replacing the closing socket resets every subscription to idle.
        // The new socket never opens, so the server doesn't see a second connection.
        ActionCable.adapters.WebSocket = class {}
        consumer.disconnect()
        consumer.connect()
      }
    })
    consumer.subscriptions.create("chat", {
      connected() { calls.push("second") }
    })

    setTimeout(() => {
      assert.deepEqual(calls, ["first"])
      done()
    }, 20)
  })

  consumerTest("a subscription unsubscribed by a sibling's rejected callback is not rejected", ({consumer, server, assert, done}) => {
    server.on("message", (message) => {
      const {command, identifier} = JSON.parse(message)
      if (command === "subscribe") {
        setTimeout(() => server.send(JSON.stringify({identifier, type: ActionCable.INTERNAL.message_types.rejection})), 5)
      }
    })

    const calls = []
    consumer.subscriptions.create("chat", {
      rejected() { calls.push("first"); second.unsubscribe() }
    })
    const second = consumer.subscriptions.create("chat", {
      rejected() { calls.push("second") }
    })
    consumer.subscriptions.create("chat", {
      rejected() {
        calls.push("third")
        assert.deepEqual(calls, ["first", "third"])
        done()
      }
    })
  })

  consumerTest("a subscription unsubscribed by a sibling's received callback does not receive the message", ({consumer, server, assert, done}) => {
    const calls = []
    const first = consumer.subscriptions.create("chat", {
      received() { calls.push("first"); second.unsubscribe() }
    })
    const second = consumer.subscriptions.create("chat", {
      received() { calls.push("second") }
    })
    consumer.subscriptions.create("chat", {
      received() { calls.push("third") }
    })

    server.broadcastTo(first, {message: "hello"}, () => {
      assert.deepEqual(calls, ["first", "third"])
      done()
    })
  })

  consumerTest("a subscription unsubscribed by a sibling's disconnected callback is not disconnected", ({consumer, server, assert, done}) => {
    const calls = []
    consumer.subscriptions.create("chat", {
      disconnected() { calls.push("first"); second.unsubscribe() }
    })
    const second = consumer.subscriptions.create("notifications", {
      disconnected() { calls.push("second") }
    })
    consumer.subscriptions.create("appearance", {
      disconnected() {
        calls.push("third")
        assert.deepEqual(calls, ["first", "third"])
        done()
      }
    })

    server.close()
  })
})
