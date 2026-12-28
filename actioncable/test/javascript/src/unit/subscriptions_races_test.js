import consumerTest from "../test_helpers/consumer_test_helper"
import * as ActionCable from "../../../../app/javascript/action_cable/index"

const {module} = QUnit

// These tests ensure the client prevents race conditions in subscription management caused by the fact that the server process commands concurrently.
// The first two tests use the same scenario: rapid subscribe-unsubscribe-subscribe command sequence. Depending on the order of server-side completeness and confirmation message delivery, various state corruptions might occur.
module("ActionCable.Subscriptions race conditions", (hooks) => {
  const originalCooldownInterval = ActionCable.Subscriptions.subscribeCooldownInterval
  hooks.beforeEach(() => ActionCable.Subscriptions.subscribeCooldownInterval = 60)
  hooks.afterEach(() => ActionCable.Subscriptions.subscribeCooldownInterval = originalCooldownInterval)

  // Fast subscribe, slow unsubscribe: the unsubscribe is the last command to complete server-side.
  //
  // Here is the race condition we had previously and want to protect against with this test:
  // - The first subscribe confirms with a short delay; the confirmation is applied to the the second subsription by identifier, so the client believes it is connected.
  // - However, the second subscribe is a no-op (already subscribed server-side).
  // - Then the unsubscribe finally completes and removes the subscription from the server.
  // - The client now holds a "ghost" subscription: connected, but unknown to the server.
  consumerTest("slow unsubscribe should not affect re-subscribe", ({ consumer, server, assert, done }) => {
    let serverSubscriptions = {}

    server.on("message", (message) => {
      const { command, identifier } = JSON.parse(message)
      if (command === "subscribe") {
        if (serverSubscriptions[identifier]) return

        serverSubscriptions[identifier] = true
        setTimeout(() => {
          server.send(JSON.stringify({ identifier: identifier, type: ActionCable.INTERNAL.message_types["confirmation"] }))
        }, 20)
      } else if (command === "unsubscribe") {
        if (!serverSubscriptions[identifier]) return

        // Emulate slow unsubscribed callback
        setTimeout(() => {
          delete serverSubscriptions[identifier]
        }, 50)
      }
    })

    let connectedCalled = false

    const first = consumer.subscriptions.create("notifications")
    first.unsubscribe()
    const second = consumer.subscriptions.create("notifications", {
      connected() { connectedCalled = true }
    })

    setTimeout(() => {
      assert.ok(connectedCalled, "client received a confirmation and believes it is subscribed")
      assert.ok(serverSubscriptions[second.identifier], "server agrees the channel is subscribed")
      assert.equal(consumer.subscriptions.guarantor.pendingIdentifiers.size, 0, "no pending identifiers")
      done()
    }, 150)
  })

  // Slower subscribe, fast unsubscribe: the unsubscribe completes before the first subscribe and no-op, the confirmation arrives in-between unsubscribe and the second subscribe.
  //
  // Reported in https://github.com/rails/rails/issues/44652.
  //
  // Here is the race condition we had previously and want to protect against with this test:
  // - The unsubscribe completes quickly and does nothing (there is no subscription registered yet).
  // - The first subscribe confirms with a delay; the confirmation lands in the gap between the unsubscribe and the re-subscribe, when no subscription is registered for the identifier, so it is ignored by the client.
  // - The second subscribe is a no-op (already subscribed server-side), so its confirmation never comes and the client never fires connected.
  // - The client is stuck pending: the server has the channel subscribed, but the client believes it is not connected.
  consumerTest("fast unsubscribe should not swallow re-subscribe confirmation", ({ consumer, server, assert, done }) => {
    let serverSubscriptions = {}

    server.on("message", (message) => {
      const { command, identifier } = JSON.parse(message)
      if (command === "subscribe") {
        // Emulate slow subscribed callback
        setTimeout(() => {
          if (serverSubscriptions[identifier]) return

          serverSubscriptions[identifier] = true
          server.send(JSON.stringify({ identifier, type: ActionCable.INTERNAL.message_types["confirmation"] }))
        }, 30)
      } else if (command === "unsubscribe") {
        // Fast unsubscribed callback
        setTimeout(() => {
          delete serverSubscriptions[identifier]
        }, 5)
      }
    })

    let connectedCalled = false

    const first = consumer.subscriptions.create("slow_notifications")
    first.unsubscribe()

    // Re-subscribe only after the stale confirmation (~30ms) has come and gone, so it lands in the gap and is ignored.
    setTimeout(() => {
      const second = consumer.subscriptions.create("slow_notifications", {
        connected() { connectedCalled = true }
      })

      setTimeout(() => {
        assert.ok(connectedCalled, "client received a confirmation and believes it is subscribed")
        assert.ok(serverSubscriptions[second.identifier], "server agrees the channel is subscribed")
        assert.equal(consumer.subscriptions.guarantor.pendingIdentifiers.size, 0, "no pending identifiers")
        done()
      }, 150)
    }, 50)
  })

  consumerTest("stale confirmation during a postponed subscribe does not stall re-subscribe", ({ consumer, server, assert, done }) => {
    let serverSubscriptions = {}

    server.on("message", (message) => {
      const { command, identifier } = JSON.parse(message)
      if (command === "subscribe") {
        setTimeout(() => {
          if (serverSubscriptions[identifier]) return

          serverSubscriptions[identifier] = true
          server.send(JSON.stringify({ identifier, type: ActionCable.INTERNAL.message_types["confirmation"] }))
        }, 30)
      } else if (command === "unsubscribe") {
        setTimeout(() => {
          delete serverSubscriptions[identifier]
        }, 5)
      }
    })

    let connectedCalled = false

    const first = consumer.subscriptions.create("slow_notifications")
    first.unsubscribe()
    const second = consumer.subscriptions.create("slow_notifications", {
      connected() { connectedCalled = true }
    })

    setTimeout(() => {
      assert.ok(connectedCalled, "client received a confirmation and believes it is subscribed")
      assert.ok(serverSubscriptions[second.identifier], "server agrees the channel is subscribed")
      assert.equal(consumer.subscriptions.guarantor.pendingIdentifiers.size, 0, "no pending identifiers")
      done()
    }, 180)
  })

  consumerTest("stale rejection during a postponed subscribe does not reject the new subscription", ({ consumer, server, assert, done }) => {
    let subscribeCount = 0

    server.on("message", (message) => {
      const { command, identifier } = JSON.parse(message)
      if (command === "subscribe") {
        subscribeCount++
        const type = subscribeCount === 1
          ? ActionCable.INTERNAL.message_types["rejection"]
          : ActionCable.INTERNAL.message_types["confirmation"]
        setTimeout(() => {
          server.send(JSON.stringify({ identifier, type }))
        }, 20)
      }
    })

    let connectedCalled = false
    let rejectedCalled = false

    const first = consumer.subscriptions.create("notifications")
    first.unsubscribe()
    consumer.subscriptions.create("notifications", {
      connected() { connectedCalled = true },
      rejected() { rejectedCalled = true }
    })

    setTimeout(() => {
      assert.notOk(rejectedCalled, "stale rejection was ignored")
      assert.ok(connectedCalled, "postponed subscription connected")
      assert.equal(consumer.subscriptions.guarantor.pendingIdentifiers.size, 0, "no pending identifiers")
      done()
    }, 150)
  })

  consumerTest("stale confirmation flushes a postponed subscribe if cooldown is lowered to zero", ({ consumer, server, assert, done }) => {
    let serverSubscriptions = {}

    server.on("message", (message) => {
      const { command, identifier } = JSON.parse(message)
      if (command === "subscribe") {
        setTimeout(() => {
          if (serverSubscriptions[identifier]) return

          serverSubscriptions[identifier] = true
          server.send(JSON.stringify({ identifier, type: ActionCable.INTERNAL.message_types["confirmation"] }))
        }, 30)
      } else if (command === "unsubscribe") {
        setTimeout(() => {
          delete serverSubscriptions[identifier]
        }, 5)
      }
    })

    let connectedCalled = false

    const first = consumer.subscriptions.create("slow_notifications")
    first.unsubscribe()
    const second = consumer.subscriptions.create("slow_notifications", {
      connected() { connectedCalled = true }
    })
    ActionCable.Subscriptions.subscribeCooldownInterval = 0

    setTimeout(() => {
      assert.ok(connectedCalled, "queued subscription was flushed after cooldown dropped to zero")
      assert.ok(serverSubscriptions[second.identifier], "server agrees the channel is subscribed")
      assert.equal(consumer.subscriptions.guarantor.pendingIdentifiers.size, 0, "no pending identifiers")
      done()
    }, 120)
  })

  consumerTest("re-subscribe is sent right away without a cooldown", ({ consumer, server, assert, done }) => {
    ActionCable.Subscriptions.subscribeCooldownInterval = 0
    const commands = []

    server.on("message", (message) => {
      commands.push(JSON.parse(message).command)
    })

    const first = consumer.subscriptions.create("notifications")
    first.unsubscribe()
    consumer.subscriptions.create("notifications")

    assert.deepEqual(consumer.subscriptions.postponedSubscribes, {}, "the subscribe was not postponed")
    setTimeout(() => {
      assert.deepEqual(commands, ["subscribe", "unsubscribe", "subscribe"])
      done()
    }, 0)
  })

  // A subscription created after the cooldown ends, while an earlier subscribe is still postponed, joins it.
  // Before, it sent its own subscribe and got confirmed. When it unsubscribed, the postponed subscription still
  // held the identifier, so no unsubscribe was sent, and the postponed subscribe then went to a server that
  // already had the identifier: it was never confirmed, and the guarantor retried forever.
  consumerTest("a subscribe joins a postponed one after the cooldown ends", ({ consumer, server, assert, done }) => {
    ActionCable.Subscriptions.subscribeCooldownInterval = 100
    const serverSubscriptions = {}

    // An in-order server: a subscribe to an identifier it already has is not confirmed again.
    server.on("message", (message) => {
      const { command, identifier } = JSON.parse(message)
      if (command === "subscribe") {
        if (serverSubscriptions[identifier]) return

        serverSubscriptions[identifier] = true
        setTimeout(() => {
          server.send(JSON.stringify({ identifier, type: ActionCable.INTERNAL.message_types["confirmation"] }))
        }, 0)
      } else if (command === "unsubscribe") {
        delete serverSubscriptions[identifier]
      }
    })

    let connectedCount = 0

    const first = consumer.subscriptions.create("notifications")
    first.unsubscribe()

    // Created during the cooldown, so its subscribe is postponed until 150ms.
    setTimeout(() => {
      consumer.subscriptions.create("notifications", {
        connected() { connectedCount++ }
      })
    }, 50)

    // Created after the cooldown ends, and unsubscribed before the postponed subscribe is sent.
    setTimeout(() => {
      const third = consumer.subscriptions.create("notifications")
      setTimeout(() => third.unsubscribe(), 10)
    }, 125)

    setTimeout(() => {
      assert.equal(connectedCount, 1, "the postponed subscription connected once")
      assert.equal(consumer.subscriptions.guarantor.pendingIdentifiers.size, 0, "no pending identifiers")
      done()
    }, 250)
  })

  consumerTest("a postponed subscribe is dropped on reset", ({ consumer, server, assert, done }) => {
    let subscribeCount = 0

    server.on("message", (message) => {
      if (JSON.parse(message).command === "subscribe") subscribeCount++
    })

    const first = consumer.subscriptions.create("notifications")
    first.unsubscribe()
    consumer.subscriptions.create("notifications")
    consumer.subscriptions.reset()

    setTimeout(() => {
      assert.equal(subscribeCount, 1, "the postponed subscribe was not sent")
      done()
    }, 100)
  })

  // The server confirms each identifier only once (hotwired/turbo-rails#777).
  consumerTest("a second subscription to a confirmed identifier connects without resubscribing", ({ consumer, server, assert, done }) => {
    let subscribeCount = 0
    let secondConnection

    server.on("message", (message) => {
      const { command, identifier } = JSON.parse(message)
      if (command !== "subscribe") return

      subscribeCount++
      if (subscribeCount === 1) {
        setTimeout(() => {
          server.send(JSON.stringify({ identifier, type: ActionCable.INTERNAL.message_types["confirmation"] }))
        }, 0)
      }
    })

    consumer.subscriptions.create("notifications", {
      connected() {
        consumer.subscriptions.create("notifications", {
          connected(info) { secondConnection = info }
        })

        setTimeout(() => {
          assert.deepEqual(secondConnection, { reconnected: false }, "the second subscription connected locally")
          assert.equal(subscribeCount, 1, "the client sent only one subscribe command")
          assert.equal(consumer.subscriptions.guarantor.pendingIdentifiers.size, 0, "no pending identifiers")
          done()
        }, 50)
      }
    })
  })

  consumerTest("reload sends a fresh subscribe for a shared identifier", ({ consumer, server, assert, done }) => {
    let subscribeCount = 0
    let connectedCount = 0
    const callbacks = { connected() { connectedCount++ } }

    server.on("message", (message) => {
      if (JSON.parse(message).command === "subscribe") subscribeCount++
    })

    const first = consumer.subscriptions.create("notifications", callbacks)
    consumer.subscriptions.create("notifications", callbacks)
    server.broadcastTo(first, { message_type: "confirmation" }, () => {
      assert.equal(connectedCount, 2)
      consumer.subscriptions.reset()
      consumer.subscriptions.reload()

      setTimeout(() => {
        assert.equal(subscribeCount, 2, "one subscribe per connection")
        assert.equal(connectedCount, 2, "both subscriptions wait for a new confirmation")
        server.broadcastTo(first, { message_type: "confirmation" }, () => {
          assert.equal(connectedCount, 4, "both subscriptions connected again")
          done()
        })
      }, 20)
    })
  })

  consumerTest("subscribing again from a rejected callback should send a new subscribe", ({ consumer, server, assert, done }) => {
    let subscribeCommands = 0

    server.on("message", (message) => {
      const { command, identifier } = JSON.parse(message)
      if (command !== "subscribe") return

      subscribeCommands++
      const type = subscribeCommands === 1 ? "rejection" : "confirmation"
      setTimeout(() => {
        server.send(JSON.stringify({ identifier, type: ActionCable.INTERNAL.message_types[type] }))
      }, 5)
    })

    let retryConnected = false

    consumer.subscriptions.create("rejected_notifications", {
      rejected() {
        consumer.subscriptions.create("rejected_notifications", {
          connected() { retryConnected = true }
        })
      }
    })
    consumer.subscriptions.create("rejected_notifications")

    setTimeout(() => {
      assert.equal(subscribeCommands, 2, "the retry sent its own subscribe")
      assert.ok(retryConnected, "the retry is connected")
      done()
    }, 100)
  })
})
