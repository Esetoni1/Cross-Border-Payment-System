import { describe, it, expect, beforeEach } from 'vitest';

// Mock contract state and functions
class CrossBorderPaymentContract {
  constructor() {
    this.reset();
  }

  reset() {
    this.paymentCounter = 0;
    this.feePercentage = 250; // 2.5%
    this.contractPaused = false;
    this.globalNonce = 0;
    this.userBalances = new Map();
    this.payments = new Map();
    this.supportedCurrencies = new Map([
      ['USD', { enabled: true, exchangeRate: 2000000, minAmount: 100, maxAmount: 100000000 }],
      ['EUR', { enabled: true, exchangeRate: 1800000, minAmount: 100, maxAmount: 100000000 }],
      ['GBP', { enabled: true, exchangeRate: 1500000, minAmount: 100, maxAmount: 100000000 }],
      ['STX', { enabled: true, exchangeRate: 1000000, minAmount: 1, maxAmount: 1000000000 }]
    ]);
  }

  getBalance(user, currency) {
    const key = `${user}-${currency}`;
    return this.userBalances.get(key) || 0;
  }

  deposit(user, currency, amount) {
    if (this.contractPaused) throw new Error('Contract paused');
    if (!this.supportedCurrencies.has(currency) || !this.supportedCurrencies.get(currency).enabled) {
      throw new Error('Currency not supported');
    }
    if (amount <= 0) throw new Error('Invalid amount');

    const key = `${user}-${currency}`;
    const currentBalance = this.getBalance(user, currency);
    this.userBalances.set(key, currentBalance + amount);
    this.globalNonce++;
    return true;
  }

  createPayment(sender, recipient, amount, currency, reference) {
    if (this.contractPaused) throw new Error('Contract paused');
    if (!this.supportedCurrencies.has(currency) || !this.supportedCurrencies.get(currency).enabled) {
      throw new Error('Currency not supported');
    }
    if (amount <= 0) throw new Error('Invalid amount');
    if (sender === recipient) throw new Error('Invalid recipient');

    const currencyInfo = this.supportedCurrencies.get(currency);
    if (amount < currencyInfo.minAmount || amount > currencyInfo.maxAmount) {
      throw new Error('Amount out of range');
    }

    const senderBalance = this.getBalance(sender, currency);
    const fee = Math.floor((amount * this.feePercentage) / 10000);
    const totalRequired = amount + fee;

    if (senderBalance < totalRequired) throw new Error('Insufficient balance');

    // Deduct from sender
    const senderKey = `${sender}-${currency}`;
    this.userBalances.set(senderKey, senderBalance - totalRequired);

    // Create payment
    const paymentId = ++this.paymentCounter;
    this.payments.set(paymentId, {
      sender,
      recipient,
      amount,
      currency,
      fee,
      status: 'pending',
      nonce: ++this.globalNonce,
      completedNonce: null,
      reference
    });

    return paymentId;
  }

  completePayment(paymentId, user) {
    if (this.contractPaused) throw new Error('Contract paused');
    
    const payment = this.payments.get(paymentId);
    if (!payment) throw new Error('Payment not found');
    if (user !== payment.recipient) throw new Error('Not authorized');
    if (payment.status !== 'pending') throw new Error('Payment already completed');

    // Add to recipient balance
    const recipientKey = `${payment.recipient}-${payment.currency}`;
    const recipientBalance = this.getBalance(payment.recipient, payment.currency);
    this.userBalances.set(recipientKey, recipientBalance + payment.amount);

    // Update payment
    payment.status = 'completed';
    payment.completedNonce = ++this.globalNonce;

    return true;
  }

  calculateFee(amount) {
    return Math.floor((amount * this.feePercentage) / 10000);
  }

  convertCurrency(amount, fromCurrency, toCurrency) {
    const fromRate = this.supportedCurrencies.get(fromCurrency)?.exchangeRate;
    const toRate = this.supportedCurrencies.get(toCurrency)?.exchangeRate;
    
    if (!fromRate || !toRate) throw new Error('Currency not supported');
    
    return Math.floor((amount * fromRate) / toRate);
  }
}

describe('Cross-Border Payment Contract', () => {
  let contract;
  const alice = 'alice.stx';
  const bob = 'bob.stx';

  beforeEach(() => {
    contract = new CrossBorderPaymentContract();
  });

  describe('Deposit functionality', () => {
    it('should allow users to deposit supported currencies', () => {
      contract.deposit(alice, 'USD', 1000);
      expect(contract.getBalance(alice, 'USD')).toBe(1000);
    });

    it('should reject deposits of unsupported currencies', () => {
      expect(() => contract.deposit(alice, 'BTC', 100))
        .toThrow('Currency not supported');
    });

    it('should reject zero or negative deposits', () => {
      expect(() => contract.deposit(alice, 'USD', 0))
        .toThrow('Invalid amount');
    });
  });

  describe('Payment creation', () => {
    beforeEach(() => {
      contract.deposit(alice, 'USD', 10000);
    });

    it('should create a payment successfully', () => {
      const paymentId = contract.createPayment(alice, bob, 1000, 'USD', 'test-ref');
      
      expect(paymentId).toBe(1);
      expect(contract.getBalance(alice, 'USD')).toBe(8975); // 10000 - 1000 - 25 fee
      
      const payment = contract.payments.get(paymentId);
      expect(payment.sender).toBe(alice);
      expect(payment.recipient).toBe(bob);
      expect(payment.amount).toBe(1000);
      expect(payment.fee).toBe(25); // 2.5% of 1000
      expect(payment.status).toBe('pending');
    });

    it('should reject payments with insufficient balance', () => {
      expect(() => contract.createPayment(alice, bob, 20000, 'USD', 'test'))
        .toThrow('Insufficient balance');
    });

    it('should reject self-payments', () => {
      expect(() => contract.createPayment(alice, alice, 1000, 'USD', 'test'))
        .toThrow('Invalid recipient');
    });

    it('should reject payments below minimum amount', () => {
      expect(() => contract.createPayment(alice, bob, 50, 'USD', 'test'))
        .toThrow('Amount out of range');
    });
  });

  describe('Payment completion', () => {
    let paymentId;

    beforeEach(() => {
      contract.deposit(alice, 'USD', 10000);
      paymentId = contract.createPayment(alice, bob, 1000, 'USD', 'test-ref');
    });

    it('should allow recipient to complete payment', () => {
      contract.completePayment(paymentId, bob);
      
      expect(contract.getBalance(bob, 'USD')).toBe(1000);
      
      const payment = contract.payments.get(paymentId);
      expect(payment.status).toBe('completed');
      expect(payment.completedNonce).toBeGreaterThan(0);
    });

    it('should reject completion by non-recipient', () => {
      expect(() => contract.completePayment(paymentId, alice))
        .toThrow('Not authorized');
    });

    it('should reject completion of non-existent payment', () => {
      expect(() => contract.completePayment(999, bob))
        .toThrow('Payment not found');
    });
  });

  describe('Fee calculation', () => {
    it('should calculate fees correctly', () => {
      expect(contract.calculateFee(1000)).toBe(25); // 2.5% of 1000
      expect(contract.calculateFee(10000)).toBe(250); // 2.5% of 10000
      expect(contract.calculateFee(100)).toBe(2); // 2.5% of 100 (rounded down)
    });
  });

  describe('Currency conversion', () => {
    it('should convert between currencies correctly', () => {
      // USD rate: 2000000, EUR rate: 1800000
      // 1000 USD = (1000 * 2000000) / 1800000 = 1111 EUR (rounded down)
      const converted = contract.convertCurrency(1000, 'USD', 'EUR');
      expect(converted).toBe(1111);
    });

    it('should handle same currency conversion', () => {
      const converted = contract.convertCurrency(1000, 'USD', 'USD');
      expect(converted).toBe(1000);
    });

    it('should reject conversion with unsupported currency', () => {
      expect(() => contract.convertCurrency(1000, 'USD', 'BTC'))
        .toThrow('Currency not supported');
    });
  });

  describe('Contract state', () => {
    it('should track payment counter correctly', () => {
      contract.deposit(alice, 'USD', 10000);
      
      expect(contract.paymentCounter).toBe(0);
      
      contract.createPayment(alice, bob, 1000, 'USD', 'ref1');
      expect(contract.paymentCounter).toBe(1);
      
      contract.createPayment(alice, bob, 500, 'USD', 'ref2');
      expect(contract.paymentCounter).toBe(2);
    });

    it('should increment global nonce on operations', () => {
      const initialNonce = contract.globalNonce;
      
      contract.deposit(alice, 'USD', 1000);
      expect(contract.globalNonce).toBe(initialNonce + 1);
      
      const paymentId = contract.createPayment(alice, bob, 500, 'USD', 'test');
      expect(contract.globalNonce).toBe(initialNonce + 2);
      
      contract.completePayment(paymentId, bob);
      expect(contract.globalNonce).toBe(initialNonce + 3);
    });
  });
});