import logger from "./logger"
import Subscription from "./subscription"
import SubscriptionGuarantor from "./subscription_guarantor"

const state = Symbol("state")

// Collection class for creating (and internally managing) channel subscriptions.
// The only method intended to be triggered by the user is ActionCable.Subscriptions#create,
// and it should be called through the consumer like so:
//
//   App = {}
//   App.cable = ActionCable.createConsumer("ws://example.com/accounts/1")
//   App.appearance = App.cable.subscriptions.create("AppearanceChannel")
//
// For more details on how you'd configure an actual channel subscription, see ActionCable.Subscription.

export default class Subscriptions {
  constructor(consumer) {
    this.consumer = consumer
    this.guarantor = new SubscriptionGuarantor(consumer)
    this.subscriptions = []

    this.pendingUnsubscribes = {}
    this.postponedSubscribes = {}
  }

  create(channelName, mixin) {
    const channel = channelName
    const params = typeof channel === "object" ? channel : {channel}
    const subscription = new Subscription(this.consumer, params, mixin)
    return this.add(subscription)
  }

  // Private

  add(subscription) {
    subscription[state] = "idle"
    this.subscriptions.push(subscription)
    this.consumer.ensureActiveConnection()
    this.notify(subscription, "initialized")
    this.subscribe(subscription)
    return subscription
  }

  remove(subscription) {
    this.forget(subscription)
    if (!this.findAll(subscription.identifier).length) {
      this.unsubscribe(subscription)
    }
    return subscription
  }

  reject(identifier) {
    // A postponed subscribe hasn't been sent yet, so ignore stale rejections for it.
    const rejected = this.findAll(identifier).filter((subscription) => subscription[state] !== "idle")
    if (rejected.length === 0) return []

    this.guarantor.forget(identifier)
    // Forget every subscription before notifying any, so that one created
    // by a rejected callback doesn't wait for a sibling.
    rejected.forEach((subscription) => {
      this.forget(subscription)
      subscription[state] = "rejected"
    })
    // A callback may unsubscribe a sibling, which then isn't notified.
    rejected.forEach((subscription) => {
      if (subscription[state] === "rejected") this.invoke(subscription, "rejected")
    })
    return rejected
  }

  forget(subscription) {
    subscription[state] = "idle"
    this.subscriptions = this.subscriptions.filter((s) => s !== subscription)
    return subscription
  }

  findAll(identifier) {
    return this.subscriptions.filter((subscription) => subscription.identifier === identifier)
  }

  reset() {
    this.guarantor.reset()
    Object.values(this.pendingUnsubscribes).forEach(clearTimeout)
    Object.values(this.postponedSubscribes).forEach(clearTimeout)
    this.pendingUnsubscribes = {}
    this.postponedSubscribes = {}
    this.subscriptions.forEach((subscription) => {
      subscription[state] = "idle"
    })
  }

  reload() {
    return this.subscriptions.map((subscription) =>
      this.subscribe(subscription))
  }

  notifyAll(callbackName, ...args) {
    return this.subscriptions.map((subscription) =>
      this.notify(subscription, callbackName, ...args))
  }

  // Only notifies a subscription that is still registered when its turn comes,
  // since an earlier callback may have unsubscribed it.
  notify(subscription, callbackName, ...args) {
    let subscriptions
    if (typeof subscription === "string") {
      subscriptions = this.findAll(subscription)
    } else {
      subscriptions = [subscription]
    }

    return subscriptions.map((subscription) =>
      (this.subscriptions.includes(subscription) ? this.invoke(subscription, callbackName, ...args) : undefined))
  }

  notifyConnected(subscription, reconnected) {
    if (subscription[state] !== "subscribed") return
    return this.notify(subscription, "connected", {reconnected})
  }

  invoke(subscription, callbackName, ...args) {
    return (typeof subscription[callbackName] === "function" ? subscription[callbackName](...args) : undefined)
  }

  subscribe(subscription) {
    if (subscription[state] === "subscribed") return

    const { identifier } = subscription

    if (this.pendingUnsubscribes[identifier] || this.postponedSubscribes[identifier]) {
      // An unsubscribe for this identifier has been issued recently.
      // Postpone sending the subscribe command to avoid race conditions at the server
      // (the server MAY process commands concurrently, not in order).
      // A subscribe made after the cooldown, while one is still postponed, joins it.
      if (this.postponedSubscribes[identifier]) return

      this.postponedSubscribes[identifier] = setTimeout(() => {
        delete this.postponedSubscribes[identifier]
        this.findAll(identifier).forEach((subscription) => this.subscribe(subscription))
      }, this.constructor.subscribeCooldownInterval)
      return
    }

    const other = this.findAll(identifier).filter((s) => s !== subscription)

    if (other.some((sub) => sub[state] === "subscribed")) {
      subscription[state] = "subscribed"
      // Invoke callback asynchronously like in real subscription
      setTimeout(() => this.notifyConnected(subscription, false), 0)
      return
    }

    if (other.some((sub) => sub[state] === "pending")) {
      subscription[state] = "pending"
      return
    }

    if (this.sendCommand(subscription, "subscribe")) {
      subscription[state] = "pending"
      this.guarantor.guarantee(identifier)
    }
  }

  unsubscribe(subscription) {
    const {identifier} = subscription
    this.guarantor.forget(identifier)
    this.sendCommand(subscription, "unsubscribe")
    this.resetUnsubscribeCooldownLater(identifier)
  }

  confirmSubscription(identifier) {
    logger.log(`Subscription confirmed ${identifier}`)
    const subscriptions = this.findAll(identifier)
    if (subscriptions.every((subscription) => subscription[state] === "idle")) {
      // Unsubscribed before confirmation arrived (or only a postponed subscribe is waiting) ->
      // ensure unsubscribed server-side so a postponed subscribe will be confirmed.
      this.unsubscribe({ identifier })
      return []
    }
    this.guarantor.forget(identifier)
    // A postponed subscribe hasn't been sent yet, so ignore stale confirmations for it.
    const confirmed = subscriptions.filter((subscription) => subscription[state] === "pending")
    confirmed.forEach((subscription) => {
      subscription[state] = "subscribed"
    })
    return confirmed
  }

  resetUnsubscribeCooldownLater(identifier) {
    if (this.pendingUnsubscribes[identifier]) {
      clearTimeout(this.pendingUnsubscribes[identifier])
      delete this.pendingUnsubscribes[identifier]
    }
    const hadPostponed = Boolean(this.postponedSubscribes[identifier])
    if (hadPostponed) {
      clearTimeout(this.postponedSubscribes[identifier])
      delete this.postponedSubscribes[identifier]
    }
    if (!this.constructor.subscribeCooldownInterval) {
      if (hadPostponed) {
        this.findAll(identifier).forEach((subscription) => this.subscribe(subscription))
      }
      return
    }

    this.pendingUnsubscribes[identifier] = setTimeout(() => {
      delete this.pendingUnsubscribes[identifier]
    }, this.constructor.subscribeCooldownInterval)

    if (hadPostponed && this.findAll(identifier).length > 0) {
      this.postponedSubscribes[identifier] = setTimeout(() => {
        delete this.postponedSubscribes[identifier]
        this.findAll(identifier).forEach((subscription) => this.subscribe(subscription))
      }, this.constructor.subscribeCooldownInterval)
    }
  }

  sendCommand(subscription, command) {
    const {identifier} = subscription
    return this.consumer.send({command, identifier})
  }
}

// How long (ms) to hold back a subscribe command after an unsubscribe has been issued
// for the same identifier. Action Cable's server handles a connection's commands in order,
// so it's off by default; set it for a server that may run an unsubscribe after a later
// subscribe.
Subscriptions.subscribeCooldownInterval = 0
