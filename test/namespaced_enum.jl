@testset "namespaced enum" begin
    Fruit, Basket = Fruits.Fruit, Fruits.Basket
    @test Basket.apple isa Fruit && isbitstype(Fruit) && sizeof(Fruit) == 1
    @test Int.(instances(Fruit)) == (0, 5, 6, 7)
    @test instances(Fruit) === (Basket.apple, Basket.pear, Basket.plum, Basket.fig)
    @test Fruit(6) === Basket.plum && Integer(Basket.pear) === 0x05
    @test_throws ArgumentError Fruit(1)
    @test_throws ArgumentError Fruit(300)
    @test Symbol(Basket.fig) === :fig && string(Basket.fig) == "fig"
    @test repr(Basket.fig) == "Basket.fig" && repr(Basket) == "Basket"
    @test Basket.apple < Basket.pear && Basket.apple != Basket.pear
    @test propertynames(Basket) == (:apple, :pear, :plum, :fig)
    @test !isdefined(Fruits, :apple)                  # members stay in the namespace
    @test_throws ArgumentError Basket.banana
    constant() = Basket.plum
    @test only(Base.return_types(constant)) === Fruit
    # Folded to a constant, which Julia 1.12 wraps in a QuoteNode.
    folded = only(only(code_typed(constant))[1].code)
    @test folded isa Core.ReturnNode && (folded.val isa QuoteNode ? folded.val.value : folded.val) === Basket.plum
    # The enum adds nothing to property access on types, which Base relies on
    # being a plain field read (see src/namespaced_enum.jl).
    @test length(methods(getproperty, (DataType, Symbol))) == 1
    @test Fruit.name isa Core.TypeName
    # A member may have the name of a field of types; it could not before.
    @eval Fruits @namespaced_enum Kind::UInt8 Kinds begin name; size end
    @test Symbol(Fruits.Kinds.name) === :name
    @test_throws Exception @eval Fruits @namespaced_enum Bad::UInt8 Bads begin a; a end
    @test_throws Exception @eval Fruits @namespaced_enum Bad::UInt8 Bads begin a = 1; b = 1 end
    @test_throws Exception @eval Fruits @namespaced_enum Bad::UInt8 Bads begin a = 256 end
    @test_throws Exception @eval Fruits @namespaced_enum Bad::Float64 Bads begin a end
    @test_throws Exception @eval Fruits @namespaced_enum Bad::UInt8 begin a end
end
